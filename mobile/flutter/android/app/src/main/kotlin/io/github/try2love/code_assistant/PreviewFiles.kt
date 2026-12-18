package io.github.try2love.code_assistant

import android.database.sqlite.SQLiteDatabase
import io.flutter.plugin.common.MethodCall
import java.io.File
import java.security.MessageDigest
import java.security.SecureRandom

// Accessed only on OfflineFiles' serial worker. This disposable database
// never contains archive rows, transfer checkpoints or draft data.
internal class PreviewFiles(
    private val file: File,
    private val seal: (String, ByteArray) -> ByteArray,
    private val open: (String, ByteArray) -> ByteArray,
) {
    private companion object {
        const val chunk = 256 * 1024
        const val single = 8 * 1024 * 1024
        const val budget = 128L * 1024 * 1024
        const val maxItems = 512
    }

    private fun ByteArray.hex() = joinToString("") { "%02x".format(it) }

    private fun <T> transaction(job: (SQLiteDatabase) -> T): T {
        check(file.parentFile!!.mkdirs() || file.parentFile!!.isDirectory)
        return SQLiteDatabase.openOrCreateDatabase(file, null).use { db ->
            db.setForeignKeyConstraintsEnabled(true)
            db.beginTransaction()
            try {
                if (db.version == 0) {
                    db.execSQL("""CREATE TABLE grants(
                        host TEXT, owner TEXT, client TEXT, account TEXT, lease TEXT UNIQUE,
                        PRIMARY KEY(host,client))""")
                    db.execSQL("""CREATE TABLE images(
                        uid INTEGER PRIMARY KEY AUTOINCREMENT, lease TEXT REFERENCES grants(lease) ON DELETE CASCADE,
                        resource TEXT, size INTEGER, stamp INTEGER, header BLOB, UNIQUE(lease,resource))""")
                    db.execSQL("""CREATE TABLE blocks(
                        image INTEGER REFERENCES images(uid) ON DELETE CASCADE,
                        seq INTEGER, data BLOB, PRIMARY KEY(image,seq))""")
                    db.version = 1
                }
                check(db.version == 1)
                job(db).also { db.setTransactionSuccessful() }
            } finally {
                db.endTransaction()
            }
        }
    }

    fun forget(host: String): Boolean {
        if (file.exists()) transaction { it.delete("grants", "host=?", arrayOf(host)) }
        return true
    }

    private fun inventory(db: SQLiteDatabase, host: String, owner: String): Map<String, Any> {
        val hash = MessageDigest.getInstance("SHA-256")
        var count = 0
        var total = 0L
        db.rawQuery("""SELECT uid,size FROM images JOIN grants USING(lease)
            WHERE host=? AND owner=? ORDER BY uid""", arrayOf(host, owner)).use { c ->
            while (c.moveToNext()) {
                count++
                total += c.getLong(1)
                hash.update("${c.getLong(0)}:${c.getLong(1)};".toByteArray())
            }
        }
        return mapOf("revision" to hash.digest().hex(), "count" to count, "bytes" to total)
    }

    private fun next(db: SQLiteDatabase): Long =
        db.compileStatement("SELECT COALESCE(MAX(stamp),0)+1 FROM images").use { it.simpleQueryForLong() }

    private fun trim(db: SQLiteDatabase) {
        db.rawQuery("SELECT COUNT(*),COALESCE(SUM(size),0) FROM images", null).use {
            if (it.moveToFirst() && it.getLong(0) <= maxItems && it.getLong(1) <= budget) return
        }
        var count = 0
        var total = 0L
        val remove = mutableListOf<String>()
        db.rawQuery("SELECT uid,size FROM images ORDER BY stamp DESC,uid DESC", null).use { c ->
            while (c.moveToNext()) {
                val size = c.getLong(1)
                total += size
                if (++count > maxItems || total > budget) remove.add(c.getString(0))
            }
        }
        for (uid in remove) db.delete("images", "uid=?", arrayOf(uid))
    }

    fun run(call: MethodCall, op: String, host: String, owner: String,
            id: (String) -> String): Any? = transaction { db ->
        val route = arrayOf(host, owner)
        when (op) {
            "previewBind" -> {
                db.delete("grants", "host=? AND owner<>?", route)
                return@transaction true
            }
            "previewStorage" -> return@transaction inventory(db, host, owner)
            "previewClear" -> {
                check(id("revision") == inventory(db, host, owner)["revision"])
                db.delete("images", "lease IN (SELECT lease FROM grants WHERE host=? AND owner=?)", route)
                return@transaction true
            }
            "previewGrant" -> {
                val client = id("client")
                val account = id("account")
                val keys = arrayOf(host, owner, client, account)
                db.rawQuery("SELECT lease FROM grants WHERE host=? AND owner=? AND client=? AND account=?", keys).use {
                    if (it.moveToFirst()) return@transaction it.getString(0)
                }
                val lease = ByteArray(32).also { SecureRandom().nextBytes(it) }.hex()
                db.execSQL("INSERT OR REPLACE INTO grants VALUES(?,?,?,?,?)", keys + lease)
                return@transaction lease
            }
        }
        val lease = id("lease")
        db.rawQuery("SELECT 1 FROM grants WHERE host=? AND owner=? AND lease=?", route + lease).use {
            check(it.moveToFirst())
        }
        val resource = id("id")
        val args = arrayOf(lease, resource)
        val where = "lease=? AND resource=?"
        val aad = "preview-v1:$host:$owner:$lease:$resource"
        when (op) {
            "previewDrop" -> db.delete("images", where, args)
            "previewTouch" -> db.execSQL("UPDATE images SET stamp=? WHERE $where AND uid=?",
                arrayOf(next(db), lease, resource, call.argument<Number>("uid")!!.toLong()))
            "previewPut" -> {
                val bytes = call.argument<ByteArray>("body")!!
                val header = call.argument<String>("header")!!
                check(bytes.size in 1..single && header.toByteArray().size in 1..512)
                val stamp = next(db)
                db.execSQL("INSERT OR REPLACE INTO images(lease,resource,size,stamp,header) VALUES(?,?,?,?,?)",
                    arrayOf(lease, resource, bytes.size, stamp, seal(aad, header.toByteArray())))
                val uid = db.compileStatement("SELECT last_insert_rowid()").use { it.simpleQueryForLong() }
                for (offset in bytes.indices step chunk) {
                    val index = offset / chunk
                    val data = bytes.copyOfRange(offset, minOf(offset + chunk, bytes.size))
                    db.execSQL("INSERT INTO blocks VALUES(?,?,?)",
                        arrayOf(uid, index, seal("$aad:$header:$index", data)))
                }
                trim(db)
            }
            "previewGet" -> {
                db.rawQuery("SELECT uid,size,header FROM images WHERE $where", args).use { c ->
                    if (!c.moveToFirst()) return@transaction null
                    val uid = c.getLong(0)
                    try {
                        val size = c.getLong(1)
                        check(size in 1L..single.toLong())
                        val sealed = c.getBlob(2)
                        check(sealed.size in 29..540)
                        val header = open(aad, sealed).decodeToString(throwOnInvalidSequence = true)
                        val body = ByteArray(size.toInt())
                        var offset = 0
                        db.rawQuery("SELECT seq,data FROM blocks WHERE image=? ORDER BY seq",
                            arrayOf(uid.toString())).use { rows ->
                            while (rows.moveToNext()) {
                                val index = offset / chunk
                                check(offset < size && rows.getLong(0) == index.toLong())
                                val part = rows.getBlob(1)
                                check(part.size == minOf(chunk, body.size - offset) + 28)
                                val plain = open("$aad:$header:$index", part)
                                plain.copyInto(body, offset)
                                offset += plain.size
                            }
                        }
                        check(offset == body.size)
                        return@transaction mapOf("uid" to uid, "header" to header, "body" to body)
                    } catch (_: Exception) {
                        db.delete("images", where, args)
                        return@transaction null
                    }
                }
            }
            else -> error("preview operation")
        }
        true
    }
}
