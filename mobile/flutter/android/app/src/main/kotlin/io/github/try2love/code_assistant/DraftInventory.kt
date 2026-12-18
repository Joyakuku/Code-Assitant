package io.github.try2love.code_assistant

import android.content.SharedPreferences
import java.security.MessageDigest
import org.json.JSONArray
import org.json.JSONObject

/** The primary index contains only session digests and occupancy bits. The encrypted index is written
 * with the draft transaction. It has no authority over the real records. */
internal class DraftInventory(
    private val read: (String) -> ByteArray?,
    private val put: (SharedPreferences.Editor, String, ByteArray?) -> Unit
) {
    private val token = Regex("[a-f0-9]{64}")
    private val invalid = mutableSetOf<String>()
    private val fields = mapOf("draft" to 1, "quotes" to 2, "files" to 4, "composition" to 8, "outbox" to 16)
    private fun name(owner: String): String {
        require(token.matches(owner))
        return "draft-inventory-v1:$owner"
    }

    private fun load(owner: String): JSONObject {
        check(owner !in invalid)
        val raw = read(name(owner)) ?: return JSONObject()
        val data = JSONObject(raw.decodeToString(throwOnInvalidSequence = true))
        for (key in data.keys()) {
            check(token.matches(key) && data.get(key) is Int && data.getInt(key) in 1..31)
        }
        return data
    }

    fun usage(owner: String): Map<String, Int> {
        val values = load(owner)
        var pending = 0
        for (key in values.keys()) if (values.getInt(key) and 16 != 0) pending++
        return mapOf("active" to values.length(), "pending" to pending)
    }

    // List only active main editors. Never enumerate the preference store or
    // decrypt message bodies to populate the list. Labels have their own AAD.
    private fun directoryName(owner: String) = "draft-directory-v1:$owner"
    private fun labels(owner: String): JSONObject {
        require(token.matches(owner))
        val bytes = read(directoryName(owner)) ?: return JSONObject()
        return JSONObject(bytes.decodeToString(throwOnInvalidSequence = true))
    }

    fun directory(owner: String): String {
        val active = load(owner)
        val labels = labels(owner)
        val result = JSONArray()
        for (session in labels.keys()) {
            if (!active.has(session)) continue
            val row = labels.getJSONObject(session)
            result.put(row.put("session", session).put("bits", active.getInt(session)))
        }
        return result.toString()
    }

    private var recent: Triple<String, ByteArray, Long>? = null
    private fun annotate(
        edit: SharedPreferences.Editor, owner: String, session: String,
        bits: Int, description: String?, write: Boolean, transition: Boolean
    ): Boolean {
        val now = System.currentTimeMillis()
        val prior = recent
        val hint = description?.let { MessageDigest.getInstance("SHA-256").digest(it.toByteArray()) }
        // Repeated typing in one editor only refreshes recency once a minute.
        if (!transition && prior?.first == session && prior.second.contentEquals(hint) &&
            (!write || now - prior.third in 0L..59999L)) return false
        if (bits == 0 && !transition) return false
        if (!write && description == null && !transition) return false
        return try {
            val entries = labels(owner)
            val old = entries.optJSONObject(session)
            val detail = description ?: old?.getString("description")
            if (bits == 0) {
                recent = null
                if (entries.remove(session) == null) return false
            } else {
                if (detail == null) return false
                val updated = if (old == null || write) now else old.getLong("updated")
                recent = hint?.let { Triple(session, it, if (write) now else 0L) }
                if (!write && old?.getString("description") == detail) return false
                entries.put(session, JSONObject().put("description", detail).put("updated", updated))
            }
            put(edit, directoryName(owner), if (entries.length() == 0) null else entries.toString().toByteArray())
            true
        } catch (_: Exception) {
            recent = null
            false // Derived labels must never prevent saving or counting a draft.
        }
    }

    private fun present(bit: Int, value: String?): Boolean {
        if (value == null) return false
        return when (bit) {
            1 -> value.isNotEmpty()
            2, 16 -> JSONObject(value).getJSONArray("items").length() > 0
            4 -> JSONArray(value).length() > 0
            8 -> JSONObject(value).let { it.optString("mode") == "plan" || it.getJSONArray("skills").length() > 0 }
            else -> error("unknown draft field")
        }
    }

    // Avoid repeated Keystore reads for consecutive keystrokes which leave
    // occupancy unchanged. Never cache the editor text or account values.
    private var last: Triple<String, String, Int>? = null

    fun update(edit: SharedPreferences.Editor, changes: Map<String, String?>, hints: Map<String, Map<String, Any>>, write: Boolean = true): Boolean {
        var dirty = false
        val groups = hints.entries.groupBy { it.value["owner"] as String }
        for ((owner, group) in groups) {
            try {
                val previous = last
                last = null
                var values: JSONObject? = null
                var changed = false
                // A single replace can touch several fields. Publish just the
                // final occupancy so a move to the outbox never loses labels.
                val touched = mutableMapOf<String, Pair<Int, String?>>()
                val transitions = mutableSetOf<String>()
                for ((key, field) in group) {
                    val bit = field["bit"] as Int
                    val session = field["session"] as String
                    check(token.matches(session) && fields[key.substringBefore(':')] == bit && key in changes)
                    val filled = present(bit, changes[key])
                    val main = key.substringAfter(':').startsWith("[")
                    val detail = field["description"] as? String
                    if (group.size == 1 && previous?.first == owner && previous.second == session &&
                        (previous.third and bit != 0) == filled) {
                        if (main) touched[session] = previous.third to detail
                        last = previous
                        continue
                    }
                    val rows = values ?: load(owner).also { values = it }
                    val before = rows.optInt(session, 0)
                    val after = if (filled) before or bit else before and bit.inv()
                    if (main) touched[session] = after to detail
                    if (before != after) {
                        transitions.add(session)
                        changed = true
                        if (after == 0) rows.remove(session) else rows.put(session, after)
                    }
                    last = Triple(owner, session, after)
                }
                if (changed) {
                    val rows = checkNotNull(values)
                    put(edit, name(owner), if (rows.length() == 0) null else rows.toString().toByteArray())
                    dirty = true
                }
                // Each valid replacement targets exactly one editor.
                if (touched.size == 1) {
                    val (session, info) = touched.entries.single()
                    if (annotate(edit, owner, session, info.first, info.second, write, session in transitions)) dirty = true
                }
            } catch (_: Exception) {
                // Never discard a draft because derived statistics failed.
                last = null
                invalid.add(owner)
            }
        }
        return dirty
    }
}
