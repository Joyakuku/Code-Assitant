package io.github.try2love.code_assistant

import android.app.Activity
import android.app.KeyguardManager
import android.content.Intent
import android.content.pm.PackageInfo
import android.content.pm.PackageManager
import android.net.Uri
import android.os.Build
import android.os.SystemClock
import android.provider.Settings
import androidx.core.content.FileProvider
import java.io.File
import java.security.MessageDigest
import java.util.UUID
import java.util.zip.ZipFile

/** Verifies a private, read-only APK on a worker. A new foreground check
 * and a single-use token are required before launching Android's installer. */
@Suppress("DEPRECATION")
internal class ReleaseInstaller(private val activity: Activity) {
    private val pm = activity.packageManager
    private val stage get() = File(activity.cacheDir.canonicalFile, "updates")
    private val flags = if (Build.VERSION.SDK_INT >= 28) PackageManager.GET_SIGNING_CERTIFICATES else PackageManager.GET_SIGNATURES
    private fun installed() = pm.getPackageInfo(activity.packageName, flags)
    private fun build(info: PackageInfo) =
        if (Build.VERSION.SDK_INT >= 28) info.longVersionCode else info.versionCode.toLong()

    private fun signer(info: PackageInfo): String {
        val cert = if (Build.VERSION.SDK_INT >= 28) info.signingInfo?.apkContentsSigners else info.signatures
        val bytes = requireNotNull(cert?.singleOrNull()).toByteArray()
        return MessageDigest.getInstance("SHA-256").digest(bytes).hex()
    }
    private fun ByteArray.hex() = joinToString("") { "%02x".format(it) }

    fun info(): Map<String, Any> {
        val app = installed()
        return mapOf("package" to app.packageName, "build" to build(app), "version" to app.versionName.orEmpty(),
            "signer" to signer(app), "cache" to stage.path)
    }

    data class Verified(val file: File, val modified: Long, val size: Long,
        val token: String = UUID.randomUUID().toString(), val time: Long = SystemClock.elapsedRealtime())

    fun verify(path: String, sha: String, target: Long, version: String): Verified {
        val file = File(path)
        require(file == file.canonicalFile && file.parentFile == stage &&
            file.name.matches(Regex("[a-f0-9]{64}\\.apk")) && file.isFile &&
            file.length() in 1L..536870912L && file.setReadOnly())
        val hash = MessageDigest.getInstance("SHA-256")
        file.inputStream().buffered().use { input ->
            val chunk = ByteArray(128 * 1024)
            while (true) {
                val count = input.read(chunk)
                if (count < 0) break
                hash.update(chunk, 0, count)
            }
        }
        require(hash.digest().hex() == sha)
        val item = requireNotNull(pm.getPackageArchiveInfo(path, flags))
        val app = installed()
        require(item.packageName == activity.packageName && build(item) == target &&
            target > build(app) && item.versionName == version && signer(item) == signer(app))
        require(item.applicationInfo!!.flags and android.content.pm.ApplicationInfo.FLAG_DEBUGGABLE == 0)
        ZipFile(file).use { zip ->
            require(Build.SUPPORTED_ABIS.any { abi ->
                listOf("libapp.so", "libflutter.so", "libbridge_tsnet.so").all {
                    zip.getEntry("lib/$abi/$it") != null
                }
            })
        }
        return Verified(file, file.lastModified(), file.length())
    }

    private var verified: Verified? = null
    fun clear() { verified = null }
    fun accept(item: Verified): String { verified = item; return item.token }

    fun open(token: String): String {
        val item = requireNotNull(verified)
        clear()
        require(item.token == token && SystemClock.elapsedRealtime() - item.time < 120000 &&
            item.file.length() == item.size && item.file.lastModified() == item.modified &&
            item.file == item.file.canonicalFile && !activity.isFinishing && !activity.isDestroyed &&
            !activity.getSystemService(KeyguardManager::class.java).isKeyguardLocked)
        if (!pm.canRequestPackageInstalls()) {
            activity.startActivity(Intent(Settings.ACTION_MANAGE_UNKNOWN_APP_SOURCES,
                Uri.parse("package:${activity.packageName}")))
            return "permission"
        }
        val uri = FileProvider.getUriForFile(activity, "${activity.packageName}.updates", item.file)
        val intent = Intent(Intent.ACTION_INSTALL_PACKAGE, uri)
            .addFlags(Intent.FLAG_GRANT_READ_URI_PERMISSION)
        activity.startActivity(intent)
        return "installer"
    }
}
