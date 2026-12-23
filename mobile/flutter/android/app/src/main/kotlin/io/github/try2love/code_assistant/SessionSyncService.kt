package io.github.try2love.code_assistant

import android.app.Notification
import android.app.NotificationChannel
import android.app.NotificationManager
import android.app.PendingIntent
import android.app.Service
import android.content.Context
import android.content.Intent
import android.net.ConnectivityManager
import android.net.LinkProperties
import android.net.Network
import android.os.Handler
import android.os.IBinder
import android.os.Looper
import java.lang.ref.WeakReference

/**
 * Visible OS execution grant for the existing engine's read-only sync. A service
 * intent alone cannot create a connection, recover credentials or restart work.
 * Requests and service callbacks are serialized on the Android main thread.
 */
class SessionSyncService : Service() {
    private class Grant(val token: Long, val mode: String, owner: SyncHandoff) {
        val owner = WeakReference(owner)
        var promoted = false
    }

    companion object {
        private const val CHANNEL = "session-sync"
        private const val ID = 8463
        private const val STOP = "io.github.try2love.code_assistant.STOP_SYNC."
        private var current: Grant? = null

        internal fun begin(context: Context, token: Long, mode: String, owner: SyncHandoff): Boolean {
            if (current?.owner?.get() != null) return false
            current = Grant(token, mode, owner)
            try {
                val intent = Intent(context, SessionSyncService::class.java).putExtra("token", token)
                if (context.startForegroundService(intent) != null) return true
            } catch (_: RuntimeException) {
                // The system may have withdrawn visible-start eligibility or the sync quota.
            }
            current = null
            return false
        }

        internal fun end(context: Context, token: Long) {
            val grant = current?.takeIf { it.token == token } ?: return
            grant.owner.clear()
            // After startForegroundService the OS still requires promotion, even
            // if the user immediately comes back before onStartCommand runs.
            if (grant.promoted) {
                current = null
                context.stopService(Intent(context, SessionSyncService::class.java))
            }
        }
    }

    private var token = 0L
    private var watching = false
    private val routes = object : ConnectivityManager.NetworkCallback() {
        override fun onLost(network: Network) = checkRoute()
        override fun onAvailable(network: Network) = checkRoute()
        override fun onLinkPropertiesChanged(network: Network, properties: LinkProperties) = checkRoute()
    }

    private fun checkRoute() {
        val grant = current ?: return
        if (grant.token == token) grant.owner.get()?.checkRoute()
    }

    private fun notification(grant: Grant): Notification {
        val manager = getSystemService(NotificationManager::class.java)
        manager.createNotificationChannel(NotificationChannel(CHANNEL, "后台同步", NotificationManager.IMPORTANCE_LOW).apply { setSound(null, null); enableVibration(false) })
        val open = Intent(this, MainActivity::class.java)
            .addFlags(Intent.FLAG_ACTIVITY_SINGLE_TOP or Intent.FLAG_ACTIVITY_CLEAR_TOP)
        val stop = Intent(this, SessionSyncService::class.java).setAction(STOP + grant.token)
        val button = PendingIntent.getService(this, 0, stop, PendingIntent.FLAG_IMMUTABLE)
        return Notification.Builder(this, CHANNEL)
            .setSmallIcon(R.drawable.task_alert)
            .setContentTitle(if (grant.mode == "always") "持久在线" else "智能保持")
            .setContentText("正在同步对话和任务状态")
            .setVisibility(Notification.VISIBILITY_PRIVATE)
            .setCategory(Notification.CATEGORY_SERVICE)
            .setOnlyAlertOnce(true)
            .setOngoing(true)
            .setContentIntent(PendingIntent.getActivity(this, ID, open, PendingIntent.FLAG_IMMUTABLE))
            .addAction(Notification.Action.Builder(null, "停止本次同步", button).build())
            .build()
    }

    override fun onStartCommand(intent: Intent?, flags: Int, startId: Int): Int {
        val grant = current
        val owner = grant?.owner?.get()
        if (grant == null || intent == null) {
            stopSelfResult(startId)
        } else if (intent.action == STOP + grant.token) {
            finish(grant.token, "user")
        } else if (intent.getLongExtra("token", 0L) == grant.token) {
            token = grant.token
            try {
                startForeground(ID, notification(grant))
                grant.promoted = true
                if (owner == null) {
                    current = null
                    stopForeground(STOP_FOREGROUND_REMOVE)
                    stopSelfResult(startId)
                    return START_NOT_STICKY
                }
                if (!watching) {
                    getSystemService(ConnectivityManager::class.java)
                        .registerDefaultNetworkCallback(routes, Handler(Looper.getMainLooper()))
                    watching = true
                }
                owner.promoted(token)
            } catch (_: RuntimeException) {
                finish(token, "limited")
            }
        }
        return START_NOT_STICKY
    }

    private fun finish(id: Long, reason: String) {
        val grant = current
        if (grant != null && grant.token != id) return
        grant?.owner?.get()?.cancel(id, reason)
        if (current === grant) current = null
        stopForeground(STOP_FOREGROUND_REMOVE)
        stopSelf()
    }

    override fun onTaskRemoved(rootIntent: Intent?) = finish(token, "user")

    // Android 15+ enforces a cumulative time limit on dataSync services.
    override fun onTimeout(startId: Int, fgsType: Int) = finish(token, "limited")

    override fun onDestroy() {
        if (watching) getSystemService(ConnectivityManager::class.java).unregisterNetworkCallback(routes)
        current?.takeIf { it.token == token }?.owner?.get()?.cancel(token, "stopped")
        super.onDestroy()
    }

    override fun onBind(intent: Intent?): IBinder? = null
}
