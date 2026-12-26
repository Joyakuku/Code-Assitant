package io.github.try2love.code_assistant

import android.app.KeyguardManager
import android.content.Intent
import android.net.ConnectivityManager
import android.net.Uri
import android.os.Handler
import android.os.Looper
import android.os.SystemClock
import android.security.keystore.KeyGenParameterSpec
import android.security.keystore.KeyProperties
import android.util.Base64
import io.flutter.embedding.android.FlutterActivity
import io.flutter.embedding.engine.FlutterEngine
import io.flutter.plugin.common.MethodChannel
import io.github.try2love.codexbridge.PrivateNetwork
import org.json.JSONObject
import java.io.File
import java.util.concurrent.Executors
import io.flutter.plugin.common.MethodCall
import java.security.KeyStore
import java.security.MessageDigest
import java.security.SecureRandom
import javax.crypto.Cipher
import javax.crypto.KeyGenerator
import javax.crypto.SecretKey
import javax.crypto.spec.GCMParameterSpec

class MainActivity : FlutterActivity() {
    private val alerts by lazy {
        TaskAlerts(this, { read("alert-routes")?.decodeToString() }, { save("alert-routes", it.toByteArray()) })
    }
    private val reading by lazy { ReadingJournal(File(noBackupFilesDir, "reading-v2"), key) }
    private val archive by lazy { OfflineFiles(File(noBackupFilesDir, "offline")) { key } }
    private val installer by lazy { ReleaseInstaller(this) }
    private var installVisit = 0L
    private val documents by lazy { Documents(this) }
    private val prefs by lazy { getSharedPreferences("private", MODE_PRIVATE) }
    private val usage by lazy { DraftInventory(::read, ::put) }
    private val handler = Handler(Looper.getMainLooper())
    private var credential: MethodChannel.Result? = null
    private var credentialAccepted = false
    private val credentialCode = 42132
    private fun finishCredential(ok: Boolean) {
        val pending = credential
        credential = null
        credentialAccepted = false
        pending?.success(ok)
    }

    // Use the system credential screen on all supported Android versions.
    // Only a result from our outstanding request can unlock this foreground visit.
    @Suppress("DEPRECATION")
    private fun verifyDevice(result: MethodChannel.Result) {
        val lock = getSystemService(KeyguardManager::class.java)
        if (!foreground || credential != null || !lock.isDeviceSecure || lock.isDeviceLocked) {
            result.success(false)
            return
        }
        val intent = lock.createConfirmDeviceCredentialIntent("查看离线记录", "使用屏幕锁验证身份")
        if (intent == null) {
            result.success(false)
            return
        }
        credential = result
        try {
            startActivityForResult(intent, credentialCode)
        } catch (_: Exception) {
            finishCredential(false)
        }
    }
    private var foreground = false
    private var loaded = false
    @Volatile private var startEpoch = 0L
    private var starting = false
    private fun cancelStart() {
        startEpoch++
        if (starting && loaded) PrivateNetwork.stop()
        starting = false
    }

    private fun phase(observe: Boolean, read: () -> String): String {
        val revision = if (observe) try { PrivateNetwork.revision() } catch (_: UnsatisfiedLinkError) { null } else null
        val value = read()
        return if (revision == null) value else "$revision|$value"
    }

    private fun startNode(host: String, restore: Boolean, result: MethodChannel.Result) {
        check(foreground && loaded && hostPattern.matches(host) && node.idle() && !starting)
        val route = snapshot()
        if (route.isEmpty()) {
            result.error("route_offline", "网络尚未就绪", null)
            return
        }
        val ticket = ++startEpoch
        starting = true
        starts.execute {
            var ran = false
            val accepted = try {
                val root = File(noBackupFilesDir, digest(host))
                val saved = read("node:$host")
                if (restore && !NodeSession.canRestore(root, saved)) {
                    saved?.fill(0)
                    false
                } else {
                    val secret = saved ?: ByteArray(32)
                    try {
                        check(ticket == startEpoch)
                        root.mkdirs()
                        if (saved == null) {
                            SecureRandom().nextBytes(secret)
                            save("node:$host", secret)
                        }
                        val spec = root.absolutePath + "|" + host + "|" + route.substringAfter('|')
                        check(ticket == startEpoch && PrivateNetwork.start(spec,secret) == 1)
                        ran = true
                        true
                    } finally { secret.fill(0) }
                }
            } catch (_: Exception) { null } catch (_: LinkageError) { null }
            if (ran && ticket != startEpoch) PrivateNetwork.stop()
            handler.post {
                if (detached) return@post
                if (ticket != startEpoch) {
                    result.error("cancelled", "启动已取消", null)
                } else {
                    starting = false
                    if (accepted == false) result.success(false)
                    else if (accepted != true || !foreground) {
                        if (ran) PrivateNetwork.stop()
                        result.error("private", "私网启动失败，请重试", null)
                    } else {
                        val current = runCatching { snapshot() }.getOrNull()
                        if (current == route) {
                            node.started(host, route)
                            result.success(true)
                        } else {
                            PrivateNetwork.stop()
                            val code = if (current == null) "private" else "route_changed"
                            result.error(code, "无法确认原网络，请重试", null)
                        }
                    }
                }
            }
        }
    }
    private lateinit var channel: MethodChannel
    private val hostPattern = Regex("[a-z0-9-]+[.][a-z0-9-]+[.]ts[.]net")
    private val key by lazy {
        val store = KeyStore.getInstance("AndroidKeyStore").apply { load(null) }
        (store.getKey("vault", null) as? SecretKey) ?: KeyGenerator.getInstance("AES","AndroidKeyStore").run {
            init(KeyGenParameterSpec.Builder("vault", KeyProperties.PURPOSE_ENCRYPT or KeyProperties.PURPOSE_DECRYPT)
                .setBlockModes("GCM").setEncryptionPaddings("NoPadding").setKeySize(256).build())
            generateKey()
        }
    }

    private fun digest(name: String): String {
        val hex = "0123456789abcdef"
        val bytes = MessageDigest.getInstance("SHA-256").digest(name.toByteArray())
        return buildString(bytes.size * 2) {
            for (byte in bytes) {
                append(hex[(byte.toInt() ushr 4) and 15])
                append(hex[byte.toInt() and 15])
            }
        }
    }

    private fun read(name: String): ByteArray? {
        val bytes = Base64.decode(prefs.getString(digest(name), null) ?: return null, Base64.NO_WRAP)
        return Cipher.getInstance("AES/GCM/NoPadding").run {
            init(Cipher.DECRYPT_MODE, key, GCMParameterSpec(128, bytes, 0, 12))
            updateAAD(name.toByteArray())
            doFinal(bytes, 12, bytes.size - 12)
        }
    }

    private fun draftField(name: String, field: Map<String, Any>?, text: String?, write: Boolean): String? {
        if (field == null) {
            if (write) save("data:$name", text?.toByteArray())
            return text
        }
        val edit = prefs.edit()
        if (write) put(edit, "data:$name", text?.toByteArray())
        // An older build may have saved the field before aggregate counts
        // existed. Backfill only a field already read by its own editor.
        val changed = usage.update(edit, mapOf(name to text), mapOf(name to field), write)
        if (write) check(edit.commit()) else if (changed) edit.apply()
        return text
    }

    private fun save(name: String, data: ByteArray?) {
        val edit = prefs.edit()
        put(edit, name, data)
        check(edit.commit())
    }

    private fun put(edit: android.content.SharedPreferences.Editor, name: String, data: ByteArray?) {
        val entry = digest(name)
        if (data == null) edit.remove(entry) else {
            val cipher = Cipher.getInstance("AES/GCM/NoPadding")
            cipher.init(Cipher.ENCRYPT_MODE, key)
            cipher.updateAAD(name.toByteArray())
            edit.putString(entry, Base64.encodeToString(cipher.iv + cipher.doFinal(data), Base64.NO_WRAP))
        }
    }

    // Shared across Activity recreation. All data: records (including CAS and
    // inventory maintenance) use this single ordered lane.
    private companion object {
        // Serialize starts across Activity recreation. A stale worker must
        // close its own start before the next worker may enter the library.
        val starts = Executors.newSingleThreadExecutor()
        val waits = Executors.newSingleThreadExecutor()
        val packages = Executors.newSingleThreadExecutor()
        val records = Executors.newSingleThreadExecutor()
        val readingWorker = Executors.newSingleThreadExecutor()
        val operations = setOf("draftDirectory", "draftUsage", "read", "readEditor", "save", "replaceDraft")
    }

    private fun replaceDraft(expected: Map<String, String?>, changes: Map<String, String?>, fields: Map<String, Map<String, Any>>): Boolean {
        val types = setOf("outbox", "draft", "quotes", "files", "composition", "pending", "offline-edit", "offline-owner", "offline-accounts")
        require(expected.isNotEmpty() && expected.keys.all { it.substringBefore(':') in types })
        val erase = changes.keys.any { it.substringBefore(':') in setOf("files", "composition") }
        if (erase) {
            // Erasure is one exact editor, no non-null writes or receipt changes.
            val suffix = changes.keys.first().substringAfter(':')
            require(suffix.startsWith("[") && changes.values.all { it == null })
            require(changes.keys == setOf("outbox", "draft", "quotes", "files", "composition", "offline-edit")
                .map { "$it:$suffix" }.toSet())
        }
        require(changes.isNotEmpty() && changes.keys.all {
            it in expected && (erase || it.substringBefore(':') in setOf("outbox", "draft", "quotes", "offline-edit"))
        })
        // A checkpoint has no delivery authority. It must name the same
        // editor as the compared draft and the current encrypted route.
        for (key in expected.keys.filter { it.startsWith("offline-accounts:") }) {
            val host = key.substringAfter(':')
            require(hostPattern.matches(host) && !expected[key].isNullOrEmpty() &&
                !expected["offline-owner:$host"].isNullOrEmpty())
        }
        for (name in changes.keys.filter { it.startsWith("offline-edit:") }) {
            val suffix = name.substringAfter(':')
            val route = expected.keys.single { it.startsWith("offline-owner:") }
            require(hostPattern.matches(route.substringAfter(':')) && !expected[route].isNullOrEmpty())
            require("draft:$suffix" in expected && "pending:$suffix" in expected && expected["pending:$suffix"] == null)
            val rebase = changes.keys == setOf(name, "quotes:$suffix") &&
                !expected[name].isNullOrEmpty() && "outbox:$suffix" in expected &&
                "files:$suffix" in expected && "composition:$suffix" in expected
            require(changes[name] == null || changes.size == 1 || rebase)
        }
        if (expected.any { (key, value) -> read("data:$key")?.decodeToString() != value }) return false
        val edit = prefs.edit()
        changes.forEach { (name, value) -> put(edit, "data:$name", value?.toByteArray()) }
        usage.update(edit, changes, fields)
        check(edit.commit())
        return true
    }

    private fun snapshot(): String {
        val cm = getSystemService(ConnectivityManager::class.java)
        val net = cm.activeNetwork ?: return ""
        val link = cm.getLinkProperties(net) ?: return ""
        val iface = link.interfaceName ?: return ""
        return listOf(net.networkHandle.toString(),iface,link.linkAddresses.map { it.toString() }.sorted().joinToString("|")).joinToString("|")
    }

    private val node = NodeSession(object : NodeSession.Engine {
        override fun phase() = PrivateNetwork.status(0)
        override fun park() = PrivateNetwork.park() == 1
        override fun wake(host: String) = PrivateNetwork.wake(host) == 1
        override fun stop() { if (loaded) PrivateNetwork.stop() }
    }, ::snapshot, SystemClock::elapsedRealtime)

    private var networkWake: ForegroundNetworkWake? = null
    private lateinit var syncChannel: MethodChannel
    private var syncDeadline: Runnable? = null
    private fun cancelSyncDeadline() {
        syncDeadline?.let { handler.removeCallbacks(it) }
        syncDeadline = null
    }
    private val sync: SyncHandoff = SyncHandoff(object : SyncHandoff.Host {
        override fun ready(host: String): Boolean = !detached && loaded && !starting &&
            runCatching { node.readyForSync(host) }.getOrDefault(false)

        override fun launch(token: Long, mode: String): Boolean {
            if (!SessionSyncService.begin(applicationContext, token, mode, sync)) return false
            // Only bound a missing OS grant / Dart acknowledgement. A successful
            // handoff is event-driven and does not wait for this deadline.
            syncDeadline = Runnable { sync.expired(token) }.also { handler.postDelayed(it, 5000L) }
            return true
        }

        override fun release(token: Long) {
            cancelSyncDeadline()
            SessionSyncService.end(applicationContext, token)
        }

        override fun park() {
            try { node.park() } catch (_: LinkageError) { node.close() }
        }

        override fun stopped(generation: Long, reason: String) {
            if (reason == "route") node.routeLost()
            else if (reason == "user" && !foreground) node.close()
            if (!detached) syncChannel.invokeMethod("stopped", mapOf("generation" to generation, "reason" to reason))
        }
    })

    private fun handleSync(call: MethodCall, result: MethodChannel.Result) {
        val generation = call.argument<Number>("generation")?.toLong()
        if (generation == null || detached) {
            result.success(false)
            return
        }
        val host = call.argument<String>("host").orEmpty()
        val mode = call.argument<String>("mode").orEmpty()
        when (call.method) {
            "arm" -> result.success(sync.arm(host, generation, mode))
            "start" -> sync.start(host, generation, mode) { accepted ->
                if (accepted) cancelSyncDeadline()
                result.success(accepted)
            }
            "stop" -> result.success(sync.stop(generation))
            else -> result.notImplemented()
        }
    }

    override fun onNewIntent(intent: Intent) {
        super.onNewIntent(intent)
        if (alerts.receive(intent)) channel.invokeMethod("alertTap", null)
    }

    override fun onRequestPermissionsResult(code: Int, permissions: Array<out String>, results: IntArray) {
        if (code == TaskAlerts.PERMISSION) alerts.complete()
        else super.onRequestPermissionsResult(code, permissions, results)
    }

    override fun onStart() {
        super.onStart()
        sync.visible()
    }
    override fun onResume() {
        super.onResume()
        foreground = true
        networkWake?.visible(true)
        sync.resumed()
        if (credentialAccepted) handler.post {
            if (credentialAccepted) finishCredential(foreground && !getSystemService(KeyguardManager::class.java).isDeviceLocked)
        }
    }
    override fun onPause() {
        installVisit++
        installer.clear()
        foreground = false
        networkWake?.visible(false)
        sync.paused()
        super.onPause()
    }
    override fun onStop() {
        foreground = false
        networkWake?.visible(false)
        cancelStart()
        sync.hidden()
        super.onStop()
    }
    override fun onActivityResult(requestCode: Int, resultCode: Int, data: Intent?) {
        if (requestCode == credentialCode) {
            if (credential != null && resultCode == RESULT_OK) {
                credentialAccepted = true
                if (foreground) finishCredential(!getSystemService(KeyguardManager::class.java).isDeviceLocked)
            } else finishCredential(false)
            return
        }
        if (!documents.complete(requestCode, resultCode, data)) {
            super.onActivityResult(requestCode, resultCode, data)
        }
    }
    @Volatile private var detached = false

    override fun cleanUpFlutterEngine(flutterEngine: FlutterEngine) {
        detached = true
        networkWake?.detach()
        networkWake = null
        if (::syncChannel.isInitialized) syncChannel.setMethodCallHandler(null)
        sync.detach()
        if (::channel.isInitialized) channel.setMethodCallHandler(null)
        cancelStart()
        finishCredential(false)
        alerts.detach()
        installVisit++
        installer.clear()
        documents.dispose()
        handler.removeCallbacksAndMessages(null)
        node.close()
        super.cleanUpFlutterEngine(flutterEngine)
    }

    private fun record(call: MethodCall): Any? {
        val name = call.argument<String>("name").orEmpty()
        return when (call.method) {
            "readEditor" -> {
                val keys = requireNotNull(call.argument<List<String>>("keys"))
                require(keys.size in 1..10 && keys.distinct().size == keys.size)
                val hints = call.argument<Map<String, Map<String, Any>>>("fields").orEmpty()
                val values = keys.associateWith { k ->
                    val optional = k.startsWith("cursor:") || k.startsWith("reading:")
                    try {
                        read("data:$k")?.decodeToString()
                    } catch (e: Exception) {
                        if (!optional) throw e
                        null
                    }
                }
                // Backfill the legacy inventory once for this editor, after
                // all mandatory records (especially pending) have decrypted.
                if (hints.isNotEmpty()) {
                    val edit = prefs.edit()
                    if (usage.update(edit, values, hints, false)) edit.apply()
                }
                values
            }
            "draftDirectory" -> usage.directory(requireNotNull(call.argument<String>("owner")))
            "draftUsage" -> usage.usage(requireNotNull(call.argument<String>("owner")))
            "read" -> draftField(name, call.argument("field"), read("data:$name")?.decodeToString(), false)
            "save" -> draftField(name, call.argument("field"), call.argument("value"), true).let { true }
            "replaceDraft" -> replaceDraft(
                        requireNotNull(call.argument<Map<String, String?>>("expected")),
                        requireNotNull(call.argument<Map<String, String?>>("changes")),
                        call.argument<Map<String, Map<String, Any>>>("fields").orEmpty()
                    )
            else -> error("unsupported record operation")
        }
    }

    override fun configureFlutterEngine(engine: FlutterEngine) {
        super.configureFlutterEngine(engine)
        detached = false
        networkWake?.detach()
        networkWake = ForegroundNetworkWake(
            getSystemService(ConnectivityManager::class.java), handler, engine.dartExecutor.binaryMessenger
        ).also { it.visible(foreground) }
        engine.platformViewsController.registry.registerViewFactory(
            "code_assistant/reading", ReadingFactory(engine.dartExecutor.binaryMessenger)
        )
        alerts.receive(intent)
        syncChannel = MethodChannel(engine.dartExecutor.binaryMessenger, "code_assistant/background")
        syncChannel.setMethodCallHandler(::handleSync)
        MethodChannel(engine.dartExecutor.binaryMessenger, "code_assistant/reading")
            .setMethodCallHandler { call, result ->
                readingWorker.execute {
                    try {
                        val host = requireNotNull(call.argument<String>("host"))
                        val value: Any? = when (call.method) {
                            "read" -> reading.read(host)
                            "erase" -> { reading.erase(host); true }
                            "write" -> reading.write(host, call.argument<String>("receipt"),
                                requireNotNull(call.argument<ByteArray>("data")))
                            else -> error("unsupported reading operation")
                        }
                        handler.post { if (!detached) result.success(value) }
                    } catch (_: Exception) {
                        handler.post { if (!detached) result.error("reading", "本机阅读记录不可用", null) }
                    }
                }
            }
        channel = MethodChannel(engine.dartExecutor.binaryMessenger,"code_assistant/private")
        channel.setMethodCallHandler { call, result ->
            if (call.method in operations) {
                records.execute {
                    try {
                        val value = record(call)
                        handler.post { if (!detached) result.success(value) }
                    } catch (_: Exception) {
                        handler.post { if (!detached) result.error("private", "请检查本机存储", null) }
                    }
                }
                return@setMethodCallHandler
            }
            if (call.method == "verifyRelease" || call.method == "releaseInfo") {
                val visit = installVisit
                val worker = installer
                packages.execute {
                    val answer = runCatching {
                        if (call.method == "releaseInfo") worker.info()
                        else worker.verify(
                            call.argument<String>("file").orEmpty(),
                            call.argument<String>("sha256").orEmpty(),
                            call.argument<Number>("build")?.toLong() ?: 0L,
                            call.argument<String>("version").orEmpty()
                        )
                    }.getOrNull()
                    handler.post {
                        if (detached) return@post
                        if (answer == null || visit != installVisit || !foreground) {
                            result.error("package", "无法验证安装包", null)
                        } else result.success(if (answer is ReleaseInstaller.Verified) worker.accept(answer) else answer)
                    }
                }
                return@setMethodCallHandler
            }
            if (call.method == "offline") {
                archive.handle(call, result)
                return@setMethodCallHandler
            }
            if (call.method in setOf("pickDocument", "exportDocument", "documentRead", "documentClose")) {
                documents.call(call, result)
                return@setMethodCallHandler
            }
            try {
                val host = call.argument<String>("host").orEmpty()
                val value: Any? = when (call.method) {
                    "openWebsite" -> {
                        check(foreground && !detached)
                        val raw = requireNotNull(call.argument<String>("url"))
                        require(BrowserUrl.allowed(raw))
                        val target = Uri.parse(raw)
                        // Resolve a generic web handler, not a domain-specific deep link.
                        val browser = Intent(Intent.ACTION_VIEW, Uri.parse("${target.scheme}://"))
                            .addCategory(Intent.CATEGORY_BROWSABLE)
                        startActivity(Intent(Intent.ACTION_VIEW, target).apply {
                            addCategory(Intent.CATEGORY_BROWSABLE)
                            selector = browser
                        })
                        true
                    }
                    "openRelease" -> {
                        check(foreground && !detached)
                        installer.open(call.argument<String>("token").orEmpty())
                    }
                    "verifyDevice" -> {
                        verifyDevice(result)
                        return@setMethodCallHandler
                    }
                    "takeAlert" -> alerts.take()
                    "enableAlerts" -> {
                        check(foreground)
                        alerts.enable(result)
                        return@setMethodCallHandler
                    }
                    "alertsAvailable" -> alerts.available()
                    "clearAlerts" -> { alerts.clear(host); true }
                    "postAlert" -> {
                        val encoded = call.argument<String>("route").orEmpty()
                        require(encoded.length in 1..8192)
                        val route = JSONObject(encoded)
                        val allowed = if (route.has("backgroundGeneration")) {
                            sync.permitsAlert(route.optString("host"), route.getLong("backgroundGeneration"))
                        } else foreground
                        if (!allowed) "refused" else alerts.post(route, call.argument<String>("title").orEmpty(),
                            call.argument<String>("body").orEmpty())
                    }
                    "transferCache" -> cacheDir.canonicalPath
                    "load" -> {
                        val observe = call.argument<Boolean>("observe") == true
                        starts.execute {
                            val status = try {
                                System.loadLibrary("bridge_tsnet")
                                phase(observe) { PrivateNetwork.status(0) }
                            } catch (_: LinkageError) { null }
                            handler.post {
                                if (detached) return@post
                                if (status == null) result.error("library","无法加载私网组件",null)
                                else { loaded = true; result.success(status) }
                            }
                        }
                        return@setMethodCallHandler
                    }
                    "start" -> {
                        startNode(host, call.argument<Boolean>("restoreOnly") == true, result)
                        return@setMethodCallHandler
                    }
                    "waitNode" -> {
                        val revision = requireNotNull(call.argument<Number>("revision")).toLong()
                        val millis = requireNotNull(call.argument<Int>("millis"))
                        check(loaded && millis in 1..1000)
                        waits.execute {
                            val supported = try { PrivateNetwork.waitPhase(revision, millis); true }
                                catch (_: UnsatisfiedLinkError) { false }
                            handler.post { if (!detached) result.success(supported) }
                        }
                        return@setMethodCallHandler
                    }
                    "park" -> { sync.reset(); cancelStart(); node.park() }
                    "wake" -> node.wake(host, foreground)
                    "status" -> phase(call.argument<Boolean>("observe") == true) { node.status(host, foreground || sync.permits(host)) }
                    "login" -> {
                        check(foreground)
                        val deadline = node.login(host)
                        val url = Uri.parse(PrivateNetwork.status(1))
                        check(url.scheme == "https" && url.encodedAuthority == "login.tailscale.com")
                        handler.postDelayed({ node.expire(deadline) }, 300000L)
                        startActivity(Intent(Intent.ACTION_VIEW,url))
                        true
                    }
                    "stop" -> { sync.reset(); cancelStart(); node.close(); true }
                    "forget" -> {
                        check(hostPattern.matches(host) && node.idle() && loaded)
                        check(PrivateNetwork.status(0) != "closing")
                        save("node:$host", null)
                        val dir = File(noBackupFilesDir,digest(host))
                        check(!dir.exists() || dir.deleteRecursively())
                        true
                    }
                    else -> { result.notImplemented(); return@setMethodCallHandler }
                }
                result.success(value)
            } catch (_: Exception) { result.error("private","请检查网络、授权或本机存储",null) }
              catch (_: LinkageError) { result.error("library","无法加载私网组件",null) }
        }
    }
}
