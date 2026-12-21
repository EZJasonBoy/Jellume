package app.altriayu.jellume

import android.content.ActivityNotFoundException
import android.content.Intent
import android.content.pm.PackageInfo
import android.content.pm.PackageManager
import android.net.Uri
import android.os.Build
import android.provider.Settings
import androidx.core.content.FileProvider
import androidx.core.content.pm.PackageInfoCompat
import io.flutter.plugin.common.BinaryMessenger
import io.flutter.plugin.common.MethodChannel
import java.io.File
import kotlin.concurrent.thread

class UpdateFileProvider : FileProvider()

@Suppress("DEPRECATION")
private fun MainActivity.verifyUpdate(file: File, build: Long) {
    val flags = if (Build.VERSION.SDK_INT >= 28) PackageManager.GET_SIGNING_CERTIFICATES
        else PackageManager.GET_SIGNATURES
    fun PackageInfo.signers() = if (Build.VERSION.SDK_INT >= 28)
        signingInfo?.apkContentsSigners?.toSet() else signatures?.toSet()
    val current = packageManager.getPackageInfo(packageName, flags)
    // Android 9 only collects archive certificates with GET_SIGNATURES set.
    // Keep GET_SIGNING_CERTIFICATES to compare the actual current signers.
    val archiveFlags = if (Build.VERSION.SDK_INT == 28) flags or PackageManager.GET_SIGNATURES
        else flags
    val apk = requireNotNull(packageManager.getPackageArchiveInfo(file.path, archiveFlags))
    require(apk.packageName == packageName && packageName == "app.altriayu.jellume")
    require(PackageInfoCompat.getLongVersionCode(apk) == build &&
        build > PackageInfoCompat.getLongVersionCode(current))
    val trusted = current.signers()
    require(!trusted.isNullOrEmpty() && trusted == apk.signers())
}

fun MainActivity.registerDistribution(messenger: BinaryMessenger) {
    val directory = File(cacheDir, "updates")
    thread {
        val cutoff = System.currentTimeMillis() - 24 * 60 * 60 * 1000L
        directory.listFiles()?.filter { it.lastModified() < cutoff }?.forEach { it.delete() }
    }
    val standardSettings = Intent(Settings.ACTION_MANAGE_UNKNOWN_APP_SOURCES,
        Uri.parse("package:$packageName"))
    // TV firmware can replace per-app authorization with a global switch.
    // The system installer always enforces policy and confirms the update.
    @Suppress("DEPRECATION")
    fun allowed(): Boolean {
        if (Build.VERSION.SDK_INT < 26 || packageManager.canRequestPackageInstalls()) return true
        if (!isTelevision() || standardSettings.resolveActivity(packageManager) != null) return false
        return Settings.Secure.getInt(contentResolver,
            Settings.Secure.INSTALL_NON_MARKET_APPS, 0) == 1
    }

    fun openInstallSettings(): Boolean {
        val candidates = mutableListOf(standardSettings)
        if (isTelevision()) {
            candidates.add(Intent(Settings.ACTION_MANAGE_UNKNOWN_APP_SOURCES))
            candidates.add(Intent("com.xiaomi.mitv.settings.SECURITY_SETTINGS")
                .setPackage("com.xiaomi.mitv.settings"))
            candidates.add(Intent(Settings.ACTION_SECURITY_SETTINGS))
            candidates.add(Intent(Settings.ACTION_SETTINGS))
        }
        for (intent in candidates) {
            try {
                startActivity(intent)
                return true
            } catch (_: ActivityNotFoundException) {
                // Try the next settings page provided by this firmware.
            } catch (_: SecurityException) {
                // Some vendor settings pages are restricted to system apps.
            }
        }
        return false
    }

    MethodChannel(messenger, "app.altriayu.jellume/direct").setMethodCallHandler { call, result ->
        try {
            when (call.method) {
                "abis" -> result.success(Build.SUPPORTED_ABIS.toList())
                "newDownload" -> {
                    directory.mkdirs()
                    result.success(File.createTempFile("direct-", ".apk", directory).path)
                }
                "openRelease" -> {
                    result.success(openWebLink(
                        Uri.parse("https://github.com/eater-altria/Jellume/releases/latest")))
                }
                "canInstall" -> result.success(allowed())
                "requestInstall" -> {
                    result.success(Build.VERSION.SDK_INT < 26 || openInstallSettings())
                }
                "install" -> {
                    val file = File(requireNotNull(call.argument<String>("path"))).canonicalFile
                    require(file.parentFile == directory.canonicalFile && file.extension == "apk")
                    val build = requireNotNull(call.argument<Number>("build")).toLong()
                    thread {
                        val valid = runCatching { verifyUpdate(file, build) }
                            .onFailure { android.util.Log.w("DirectUpdate", "APK verification failed") }
                            .isSuccess
                        runOnUiThread {
                            val launched = runCatching {
                                check(valid && allowed() && !isDestroyed && !isFinishing && hasWindowFocus())
                                val uri = FileProvider.getUriForFile(this, "$packageName.updates", file)
                                startActivity(Intent(Intent.ACTION_VIEW)
                                    .setDataAndType(uri, "application/vnd.android.package-archive")
                                    .addFlags(Intent.FLAG_GRANT_READ_URI_PERMISSION))
                            }.onFailure { android.util.Log.w("DirectUpdate", "Installer launch failed") }
                                .isSuccess
                            result.success(launched)
                        }
                    }
                }
                else -> result.notImplemented()
            }
        } catch (_: Exception) {
            result.error("unavailable", "Update unavailable", null)
        }
    }
}
