package io.github.try2love.code_assistant

import android.os.Handler
import android.os.Looper
import android.util.AtomicFile
import io.flutter.plugin.common.MethodCall
import io.flutter.plugin.common.MethodChannel
import java.io.DataInputStream
import java.io.DataOutputStream
import java.io.File
import java.util.concurrent.Executors
import javax.crypto.Cipher
import javax.crypto.SecretKey
import javax.crypto.spec.GCMParameterSpec

/** Opaque names, separate authenticated header and body, one atomic commit per conversation.
 * The header can be read without loading large transcripts when browsing the directory. */
class OfflineFiles(private val root: File, private val secret: () -> SecretKey) {
    companion object {
        private val worker = Executors.newSingleThreadExecutor()
        private val token = Regex("[a-f0-9]{64}")
        private const val maxHeader = 65536
        private const val maxBody = 16 * 1024 * 1024
    }
    private val main = Handler(Looper.getMainLooper())

    fun handle(call: MethodCall, result: MethodChannel.Result) {
        worker.execute {
            try {
                val value = run(call)
                main.post { result.success(value) }
            } catch (_: Exception) {
                main.post { result.error("offline", "本机记录不可用，请检查存储或重新保存", null) }
            }
        }
    }

    private fun encrypt(aad: String, data: ByteArray): ByteArray =
        Cipher.getInstance("AES/GCM/NoPadding").run {
            init(Cipher.ENCRYPT_MODE, secret())
            updateAAD(aad.toByteArray())
            iv + doFinal(data)
        }

    private fun decrypt(aad: String, data: ByteArray): ByteArray =
        Cipher.getInstance("AES/GCM/NoPadding").run {
            init(Cipher.DECRYPT_MODE, secret(), GCMParameterSpec(128, data, 0, 12))
            updateAAD(aad.toByteArray())
            doFinal(data, 12, data.size - 12)
        }

    private fun readPart(input: DataInputStream, aad: String, limit: Int): ByteArray {
        val length = input.readInt()
        check(length in 29..(limit + 28))
        val bytes = ByteArray(length)
        input.readFully(bytes)
        return decrypt(aad, bytes)
    }

    private fun writeSealed(file: AtomicFile, aad: String, data: ByteArray) {
        check(data.size in 1..524288)
        val stream = file.startWrite()
        try {
            val out = DataOutputStream(stream)
            val encrypted = encrypt(aad, data)
            out.writeInt(encrypted.size)
            out.write(encrypted)
            out.flush()
            file.finishWrite(stream)
        } catch (e: Exception) {
            file.failWrite(stream)
            throw e
        }
        DataInputStream(file.openRead()).use { check(readPart(it, aad, 524288).contentEquals(data)) }
    }

    private val previews = PreviewFiles(File(root, "previews.db"), ::encrypt, ::decrypt)

    private fun run(call: MethodCall): Any? {
        fun id(field: String) = call.argument<String>(field)!!.also { check(token.matches(it)) }
        val host = id("host")
        val computer = File(root, host)
        val operation = call.argument<String>("op")
        if (operation == "forget") {
            previews.forget(host)
            return !computer.exists() || computer.deleteRecursively()
        }
        if (operation == "previewForget") return previews.forget(host)
        if (operation != null && operation.startsWith("preview")) {
            return previews.run(call, operation, host, id("owner"), ::id)
        }
        val owner = id("owner")
        val download = call.argument<Boolean>("download") == true
        val ownerDir = File(computer, owner)
        val dir = if (download) File(ownerDir, "downloads") else ownerDir
        check(dir.mkdirs() || dir.isDirectory)
        val prefix = if (download) "download-v1:$host:$owner:" else "archive-v1:$host:$owner:"
        // Never expose arbitrary paths to Dart. Recompute the exact selection
        // on this same serial worker before deleting any incomplete transfer.
        if (operation == "storage" || operation == "discardStaging") {
            check(!download)
            val downloads = File(ownerDir, "downloads")
            val candidates = mutableListOf<File>()
            val pattern = Regex("[a-f0-9]{64}\\.parts")
            if (downloads.exists()) {
                candidates.addAll((downloads.listFiles() ?: error("downloads"))
                    .filter { it.isDirectory && pattern.matches(it.name) })
            }
            candidates.addAll((ownerDir.listFiles() ?: error("archive")).filter {
                val key = it.name.removeSuffix(".parts")
                it.isDirectory && pattern.matches(it.name) &&
                    listOf("", ".bak", ".new").none { suffix -> File(ownerDir, key + suffix).exists() }
            })
            var bytes = 0L
            val hash = java.security.MessageDigest.getInstance("SHA-256")
            for (folder in candidates.sortedBy { it.path }) {
                for (item in folder.walkTopDown().onFail { _, e -> throw e }.toList().sortedBy { it.path }) {
                    if (item.isFile) bytes += item.length()
                    hash.update("${item.relativeTo(ownerDir)}:${item.length()}:${item.lastModified()}\n".toByteArray())
                }
            }
            val revision = hash.digest().joinToString("") { "%02x".format(it) }
            if (operation == "storage") {
                return mapOf("revision" to revision, "bytes" to bytes, "count" to candidates.size)
            }
            check(revision == id("revision"))
            for (folder in candidates) check(folder.deleteRecursively())
            return true
        }
        if (download && operation == "pending") {
            val cutoff = System.currentTimeMillis() - 24 * 60 * 60 * 1000L
            val folders = (dir.listFiles() ?: error("downloads")).filter { it.isDirectory }
                .sortedByDescending { File(it, "pending").lastModified() }
            for ((i, folder) in folders.withIndex()) {
                val stamp = File(folder, "pending").lastModified()
                if (i >= 3 || (if (stamp > 0) stamp else folder.lastModified()) < cutoff) {
                    check(folder.deleteRecursively())
                }
            }
        }
        if (operation == "list") {
            return (dir.listFiles() ?: error("directory")).filter { it.isFile && token.matches(it.name) }.map { file ->
                val header = try {
                    DataInputStream(AtomicFile(file).openRead()).use {
                        readPart(it, prefix + file.name, maxHeader).decodeToString(throwOnInvalidSequence = true)
                    }
                } catch (_: Exception) { null }
                val bytes = File(dir, file.name + ".parts").walkTopDown().filter { it.isFile }.sumOf { it.length() }
                mapOf("id" to file.name, "header" to header, "bytes" to file.length() + bytes)
            }
        }
        val session = id("id")
        val aad = prefix + session
        val file = AtomicFile(File(dir, session))
        val parts = File(dir, "$session.parts")
        val pending = AtomicFile(File(parts, "pending"))
        if (operation == "reset") {
            pending.delete()
            return !pending.baseFile.exists()
        }
        if (operation == "pending" || operation == "checkpoint" ||
            operation == "block" || operation == "stage") {
            val checkpoint = operation == "pending" || operation == "checkpoint"
            val suffix = if (checkpoint) "pending" else {
                val n = call.argument<Int>("index")!!
                check(n in 0..(if (download) 2047 else 39))
                id("version") + "/" + n
            }
            val target = if (checkpoint) pending else AtomicFile(File(parts, suffix))
            val tag = "$aad:parts:$suffix"
            if (operation == "pending" || operation == "block") {
                if (!target.baseFile.exists()) return null
                return DataInputStream(target.openRead()).use {
                    val data = readPart(it, tag, 524288)
                    check(it.read() == -1)
                    data
                }
            }
            val parent = target.baseFile.parentFile!!
            check(parent.mkdirs() || parent.isDirectory)
            writeSealed(target, tag, call.argument<ByteArray>("data")!!)
            return true
        }
        if (operation == "drop") {
            call.argument<String>("expectedHeader")?.let { expected ->
                check(!download && file.baseFile.exists())
                DataInputStream(file.openRead()).use {
                    check(readPart(it, aad, maxHeader).decodeToString(throwOnInvalidSequence = true) == expected)
                }
            }
            check(!parts.exists() || parts.deleteRecursively())
            file.delete()
            return !file.baseFile.exists()
        }
        if (operation == "get") {
            if (!file.baseFile.exists()) return null
            return DataInputStream(file.openRead()).use {
                val header = readPart(it, aad, maxHeader).decodeToString(throwOnInvalidSequence = true)
                val data = readPart(it, "$aad:$header", maxBody)
                check(it.read() == -1)
                mapOf("header" to header, "body" to data)
            }
        }
        check(operation == "put")
        if (call.argument<Boolean>("insertOnly") == true) {
            check(!file.baseFile.exists() && !File(dir, "$session.bak").exists())
        }
        val header = call.argument<String>("header")!!
        val body = call.argument<ByteArray>("body")!!
        check(header.toByteArray().size in 1..maxHeader && body.size in 1..maxBody)
        val stream = file.startWrite()
        try {
            val out = DataOutputStream(stream)
            fun part(tag: String, bytes: ByteArray) {
                val sealed = encrypt(tag, bytes)
                out.writeInt(sealed.size)
                out.write(sealed)
            }
            part(aad, header.toByteArray())
            part("$aad:$header", body)
            out.flush()
            file.finishWrite(stream)
        } catch (e: Exception) {
            file.failWrite(stream)
            throw e
        }
        // AtomicFile can log a failed rename without throwing. Require the new revision.
        DataInputStream(file.openRead()).use {
            check(readPart(it, aad, maxHeader).contentEquals(header.toByteArray()))
        }
        if (call.argument<Boolean>("replaceParts") == true && parts.exists()) {
            val keep = call.argument<List<String>>("versions")!!.toSet()
            for (child in parts.listFiles() ?: error("parts")) {
                if (child.name !in keep) check(child.deleteRecursively())
            }
            if (keep.isEmpty()) check(parts.delete())
        }
        return true
    }
}
