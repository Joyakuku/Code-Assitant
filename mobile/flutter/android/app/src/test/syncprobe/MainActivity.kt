package io.github.try2love.code_assistant

import android.app.Activity
import android.app.ActivityManager
import android.app.NotificationManager
import android.content.BroadcastReceiver
import android.content.Context
import android.content.Intent
import android.util.Log
import org.json.JSONObject
import java.lang.ref.WeakReference

/** Standalone emulator fixture. The APK has no Internet permission and no tsnet library. */
class MainActivity : Activity(), SyncHandoff.Host {
    companion object {
        private var visible = WeakReference<MainActivity>(null)
        fun recreateVisible() = checkNotNull(visible.get()).recreate()
    }
    private val sync = SyncHandoff(this)
    private var generation = 0L
    private val computer = "synthetic"
    override fun ready(host: String) = host == computer
    override fun launch(token: Long, mode: String) = SessionSyncService.begin(applicationContext, token, mode, sync)
    override fun release(token: Long) = SessionSyncService.end(applicationContext, token)
    override fun park() { Log.i("SyncProbe", "parked") }
    override fun stopped(generation: Long, reason: String) { Log.i("SyncProbe", "stopped $reason") }

    override fun onStart() {
        super.onStart()
        sync.visible()
    }

    override fun onResume() {
        super.onResume()
        sync.resumed()
        visible = WeakReference(this)
        if (generation == 0L) verifyAlertRoutes()
        sync.stop(generation)
        check(sync.arm(computer, ++generation, "smart"))
        Log.i("SyncProbe", "visible $generation")
    }

    override fun onPause() {
        visible.clear()
        sync.paused()
        super.onPause()
    }

    override fun onStop() {
        sync.hidden()
        if (isChangingConfigurations) {
            sync.detach()
            Log.i("SyncProbe", "old owner detached")
            super.onStop()
            return
        }
        sync.start(computer, generation, "smart") { started ->
            if (started && sync.permits(computer)) Log.i("SyncProbe", "granted $generation")
        }
        super.onStop()
    }

    override fun onDestroy() {
        sync.detach()
        super.onDestroy()
    }
}

class ProbeControl : BroadcastReceiver() {
    override fun onReceive(context: Context, intent: Intent) {
        when (intent.action) {
            "probe.recreate" -> MainActivity.recreateVisible()
            "probe.stop" -> context.getSystemService(NotificationManager::class.java)
                .activeNotifications.single().notification.actions.single().actionIntent.send()
            "probe.remove" -> context.getSystemService(ActivityManager::class.java)
                .appTasks.single().finishAndRemoveTask()
        }
    }
}

// Simulate a loss of the platform reply before the cursor reaches disk. The
// route store is recreated from its last saved value at each retry.
private fun verifyAlertRoutes() {
    var saved: String? = null
    val cancelled = mutableSetOf<String>()
    fun registry() = AlertRoutes({ saved }, { saved = it }) { cancelled.add(it) }
    fun event(scope: String = "a") = JSONObject()
        .put("scope", scope).put("host", "local").put("entry", "demo").put("id", "task")
        .put("stream", "one").put("sequence", 42).put("backgroundGeneration", 1)
    var token = ""
    val interrupted = runCatching {
        registry().post(event()) { token = it; error("interrupted") }
    }
    check(interrupted.isFailure && token.length == 64)
    var posted = 0
    check(registry().post(event().put("backgroundGeneration", 2)) { check(it == token); posted++ })
    check(!registry().post(event()) { error("repeated notification") })
    check(posted == 1)
    val received = JSONObject(checkNotNull(registry().take(token)))
    check(received.getLong("sequence") == 42L && !received.has("backgroundGeneration") &&
        !received.has("posted") && !received.has("opened"))
    check(registry().take(token) == null)
    registry().post(event()) { error("already opened") }
    registry().post(event("b")) { check(it != token); posted++ }
    registry().post(event().put("stream", "two")) { check(it != token); posted++ }
    check(posted == 3)
    registry().clear("local")
    check(cancelled.size == 3 && JSONObject(saved!!).length() == 0)
    val legacy = event().apply { remove("sequence") }
    registry().post(legacy) { token = it }
    check(registry().take(token) != null && registry().take(token) == null)
    Log.i("SyncProbe", "alert receipts verified")
}
