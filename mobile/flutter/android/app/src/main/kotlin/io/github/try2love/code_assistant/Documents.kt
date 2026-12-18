package io.github.try2love.code_assistant

import android.app.Activity
import android.content.Intent
import android.net.Uri
import android.os.Handler
import android.os.Looper
import android.provider.OpenableColumns
import io.flutter.plugin.common.MethodCall
import io.flutter.plugin.common.MethodChannel
import java.io.File
import java.io.InputStream
import java.util.UUID
import java.util.concurrent.Executors

/** One user-selected document at a time. URIs and persisted grants never cross
 *  the platform channel. Provider reads and writes run outside the UI thread. */
class Documents(private val activity: Activity) {
    private val main = Handler(Looper.getMainLooper())
    private val worker = Executors.newSingleThreadExecutor()
    private val resolver = activity.contentResolver
    private var pending: MethodChannel.Result? = null
    private var output: File? = null
    private var source: InputStream? = null
    private var handle = ""
    @Volatile private var destroyed = false

    private fun run(result: MethodChannel.Result, block: () -> Any?) {
        worker.execute {
            try {
                val value = block()
                main.post { if (!destroyed) result.success(value) }
            } catch (_: Exception) {
                main.post { if (!destroyed) result.error("document", "无法读取或保存所选文件", null) }
            }
        }
    }

    fun call(call: MethodCall, result: MethodChannel.Result) {
        try {
            when (call.method) {
                "pickDocument", "exportDocument" -> {
                    check(pending == null)
                    val save = call.method == "exportDocument"
                    val intent = Intent(if (save) Intent.ACTION_CREATE_DOCUMENT else Intent.ACTION_OPEN_DOCUMENT)
                        .addCategory(Intent.CATEGORY_OPENABLE)
                        .putExtra(Intent.EXTRA_LOCAL_ONLY, true)
                    intent.type = if (save) "application/octet-stream" else if (call.argument<Boolean>("image") == true) "image/*" else "*/*"
                    if (save) {
                        val name = requireNotNull(call.argument<String>("name"))
                        check(name.isNotBlank() && !name.contains('/') && !name.contains('\\'))
                        val path = File(requireNotNull(call.argument<String>("file"))).canonicalFile
                        check(path.isFile && path.parentFile?.parentFile == activity.cacheDir.canonicalFile &&
                            path.parentFile!!.name.startsWith("assistant-transfer-") && path.name == "verified")
                        output = path
                        intent.putExtra(Intent.EXTRA_TITLE, name)
                    }
                    pending = result
                    try { activity.startActivityForResult(intent, REQUEST) }
                    catch (e: Exception) { pending = null; output = null; throw e }
                }
                "documentRead", "documentClose" -> run(result) {
                    check(handle.isNotEmpty() && call.argument<String>("id") == handle)
                    if (call.method == "documentClose") {
                        release()
                        true
                    } else {
                        val count = requireNotNull(call.argument<Int>("count"))
                        check(count in 1..1048576)
                        val stream = requireNotNull(source)
                        val bytes = ByteArray(count)
                        var used = 0
                        while (used < count && !destroyed) {
                            val n = stream.read(bytes, used, count - used)
                            if (n == -1) break
                            check(n > 0)
                            used += n
                        }
                        if (used == count) bytes else bytes.copyOf(used)
                    }
                }
                else -> result.notImplemented()
            }
        } catch (_: Exception) { result.error("picker", "无法打开系统文件选择器", null) }
    }

    private fun release() {
        handle = ""
        runCatching { source?.close() }
        source = null
    }

    fun complete(code: Int, status: Int, intent: Intent?): Boolean {
        if (code != REQUEST) return false
        val callback = pending ?: return true
        val save = output
        pending = null
        output = null
        val uri = intent?.data
        if (status != Activity.RESULT_OK || uri == null) {
            callback.success(null)
            return true
        }
        run(callback) {
            check(uri.scheme == "content" && !uri.authority.isNullOrEmpty())
            if (save == null) open(uri) else {
                val size = save.length()
                save.inputStream().use { input ->
                    requireNotNull(resolver.openOutputStream(uri,"wt")).use { out ->
                        check(input.copyTo(out, 65536) == size)
                    }
                }
                true
            }
        }
        return true
    }

    private fun open(uri: Uri): Map<String, Any> {
        release()
        val (name, size) = requireNotNull(resolver.query(uri, arrayOf(OpenableColumns.DISPLAY_NAME,
            OpenableColumns.SIZE), null, null, null)).use { row ->
            check(row.moveToFirst())
            val length = row.getColumnIndexOrThrow(OpenableColumns.SIZE)
            check(!row.isNull(length))
            requireNotNull(row.getString(row.getColumnIndexOrThrow(OpenableColumns.DISPLAY_NAME))) to row.getLong(length)
        }
        check(size >= 0)
        source = requireNotNull(resolver.openInputStream(uri))
        handle = UUID.randomUUID().toString()
        return mapOf("id" to handle, "name" to name, "size" to size)
    }

    fun dispose() {
        destroyed = true
        pending = null
        output = null
        worker.execute { release() }
        worker.shutdown()
    }

    companion object { private const val REQUEST = 42131 }
}
