package io.github.try2love.code_assistant

import android.Manifest
import android.app.Activity
import android.app.Notification
import android.app.NotificationChannel
import android.app.NotificationManager
import android.app.PendingIntent
import android.content.Intent
import android.content.pm.PackageManager
import android.os.Build
import io.flutter.plugin.common.MethodChannel
import org.json.JSONObject
import java.security.SecureRandom

/** An exported Activity can receive arbitrary Intents. Only opaque, random,
 * locally issued one-shot keys can resolve to an encrypted destination. */
class TaskAlerts(
    private val activity: Activity,
    private val read: () -> String?,
    private val save: (String) -> Unit
) {
    companion object {
        const val PERMISSION = 7241
        private const val CHANNEL = "tasks"
        private const val ACTION = "io.github.try2love.code_assistant.TASK."
    }

    private val manager = activity.getSystemService(NotificationManager::class.java)
    private var request: MethodChannel.Result? = null
    private var pending: String? = null
    private val random = SecureRandom()

    fun receive(intent: Intent?): Boolean {
        val action = intent?.action ?: return false
        if (!action.startsWith(ACTION)) return false
        val token = action.removePrefix(ACTION)
        if (!Regex("[0-9a-f]{64}").matches(token)) return false
        pending = token
        return true
    }

    private fun routes() = JSONObject(read() ?: "{}")

    fun take(): String? {
        val token = pending ?: return null
        pending = null
        val records = routes()
        val route = records.remove(token) as? String ?: return null
        save(records.toString())
        return route
    }

    fun available(): Boolean = manager.areNotificationsEnabled() &&
        manager.getNotificationChannel(CHANNEL)?.importance != NotificationManager.IMPORTANCE_NONE

    fun enable(result: MethodChannel.Result) {
        check(request == null)
        manager.createNotificationChannel(NotificationChannel(CHANNEL, "任务提醒", NotificationManager.IMPORTANCE_DEFAULT))
        if (Build.VERSION.SDK_INT >= 33 && activity.checkSelfPermission(Manifest.permission.POST_NOTIFICATIONS) != PackageManager.PERMISSION_GRANTED) {
            activity.requestPermissions(arrayOf(Manifest.permission.POST_NOTIFICATIONS), PERMISSION)
            request = result
        } else result.success(available())
    }

    fun complete() {
        request?.success(available())
        request = null
    }

    fun clear(host: String) {
        val records = routes()
        for (key in records.keys().asSequence().toList()) {
            if (JSONObject(records.getString(key)).getString("host") == host) {
                records.remove(key)
                manager.cancel(key, 1)
            }
        }
        save(records.toString())
    }

    fun post(route: String, title: String, body: String): Boolean {
        if (!available() || route.length !in 1..8192) return false
        val records = routes()
        val token = ByteArray(32).also(random::nextBytes).joinToString("") { "%02x".format(it) }
        while (records.length() >= 64) {
            val old = records.keys().next()
            records.remove(old)
            manager.cancel(old, 1)
        }
        records.put(token, route)
        save(records.toString())
        val target = Intent(activity, MainActivity::class.java).apply {
            action = ACTION + token
            flags = Intent.FLAG_ACTIVITY_SINGLE_TOP or Intent.FLAG_ACTIVITY_CLEAR_TOP
        }
        val open = PendingIntent.getActivity(activity, 0, target, PendingIntent.FLAG_IMMUTABLE or PendingIntent.FLAG_ONE_SHOT)
        val message = Notification.Builder(activity, CHANNEL)
            .setSmallIcon(R.drawable.task_alert)
            .setContentTitle(title.take(160)).setContentText(body.take(600))
            .setContentIntent(open).setAutoCancel(true).setOnlyAlertOnce(true)
            .setVisibility(Notification.VISIBILITY_PRIVATE).build()
        manager.notify(token, 1, message)
        return true
    }
}
