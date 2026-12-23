package io.github.try2love.code_assistant

import org.json.JSONObject
import java.security.SecureRandom

/**
 * Main-thread, encrypted one-shot routes. The gateway event is the identity
 * for delivery, never the notification tag or the exported Activity action.
 */
internal class AlertRoutes(
    private val read: () -> String?,
    private val save: (String) -> Unit,
    private val cancel: (String) -> Unit
) {
    private val random = SecureRandom()
    private fun routes() = JSONObject(read() ?: "{}")

    private fun sameEvent(a: JSONObject, b: JSONObject): Boolean {
        if (!a.has("sequence") || a.optLong("sequence") != b.optLong("sequence")) return false
        return listOf("host", "scope", "entry", "id", "stream").all { a.optString(it) == b.getString(it) }
    }

    fun clear(host: String) {
        val records = routes()
        for (key in records.keys().asSequence().toList()) {
            if (JSONObject(records.getString(key)).getString("host") == host) {
                records.remove(key)
                cancel(key)
            }
        }
        save(records.toString())
    }

    fun take(token: String): String? {
        val records = routes()
        val route = JSONObject(records.opt(token) as? String ?: return null)
        if (route.optBoolean("opened")) return null
        if (route.has("sequence")) {
            // A click can race the Dart cursor commit. Keep a bounded delivery
            // receipt, but never resolve this opaque destination twice.
            records.put(token, route.put("posted", true).put("opened", true).toString())
            route.remove("posted")
            route.remove("opened")
        } else {
            records.remove(token)
        }
        save(records.toString())
        return route.toString()
    }

    fun post(route: JSONObject, publish: (String) -> Unit): Boolean {
        val records = routes()
        route.remove("backgroundGeneration")
        route.remove("posted")
        route.remove("opened")
        val tracked = route.has("sequence")
        if (tracked) {
            val number = route.get("sequence")
            require((number is Int || number is Long) && route.getLong("sequence") in 1L..9007199254740991L)
            for (field in listOf("host", "scope", "entry", "id", "stream")) {
                require((route.get(field) as? String)?.isNotEmpty() == true)
            }
        }
        val previous = if (!tracked) null else records.keys().asSequence().firstOrNull {
            sameEvent(JSONObject(records.getString(it)), route)
        }
        val token = previous ?: ByteArray(32).also(random::nextBytes).joinToString("") { "%02x".format(it) }
        if (previous == null) {
            while (records.length() >= 64) {
                val old = records.keys().next()
                records.remove(old)
                cancel(old)
            }
            records.put(token, route.toString())
            save(records.toString())
        } else if (JSONObject(records.getString(token)).optBoolean("posted")) {
            return false
        }
        // Retrying an interrupted notify replaces the same notification. Never
        // mark an event delivered before the platform accepts the operation.
        publish(token)
        if (tracked) {
            records.put(token, route.put("posted", true).toString())
            save(records.toString())
        }
        return true
    }
}
