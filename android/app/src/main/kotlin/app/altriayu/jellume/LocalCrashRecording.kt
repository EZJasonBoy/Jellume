package app.altriayu.jellume

import android.content.Context
import androidx.core.content.pm.PackageInfoCompat
import io.sentry.ndk.NdkOptions
import io.sentry.ndk.SentryNdk
import java.io.File
import org.json.JSONArray
import org.json.JSONObject

/** No Sentry Android client, automatic initializer, logcat or HTTP transport. */
internal object LocalCrashRecording {
    private var started = false

    @Synchronized
    fun start(context: Context): String? {
        if (started) return null
        started = true
        val root = File(context.cacheDir, "crash-recording")
        val outbox = File(root, "outbox")
        val jvm = File(root, "jvm.json")
        @Suppress("DEPRECATION")
        val info = context.packageManager.getPackageInfo(context.packageName, 0)
        val release = info.versionName
        val build = PackageInfoCompat.getLongVersionCode(info).toString()
        val mappingId = runCatching {
            context.assets.open("jellume-proguard.uuid").bufferedReader().use { it.readLine() }
        }.getOrNull()
        runCatching {
            outbox.mkdirs()
            // The pinned sentry-native-ndk JNI bridge uses a file transport and
            // requires a syntactic DSN. It never receives our project's key.
            SentryNdk.init(
                NdkOptions("https://local@offline.invalid/1", false,
                    outbox.absolutePath, release, null, build, 0, null)
            )
        }

        val handler = Thread.getDefaultUncaughtExceptionHandler()
        if (handler != null) {
            Thread.setDefaultUncaughtExceptionHandler { thread, failure ->
                try {
                    val frames = JSONArray()
                    for (frame in failure.stackTrace.take(64).asReversed()) {
                        frames.put(JSONObject()
                            .put("module", frame.className)
                            .put("function", frame.methodName)
                            .put("filename", frame.fileName)
                            .put("lineno", frame.lineNumber))
                    }
                    // Throwable messages can contain a media URL or credentials.
                    jvm.writeText(JSONObject().put("platform", "java")
                        .put("release", release).put("dist", build)
                        .put("mapping_id", mappingId)
                        .put("timestamp", System.currentTimeMillis())
                        .put("type", failure.javaClass.name).put("frames", frames).toString())
                } catch (_: Throwable) {
                    // Never obstruct the system crash handler.
                } finally {
                    handler.uncaughtException(thread, failure)
                }
            }
        }

        // Only the event item is considered. Neither attachments nor the raw
        // envelope go to the server. Dart selects code frames and image IDs.
        val files = outbox.listFiles().orEmpty().filter { it.isFile } + jvm
        var result: String? = null
        for (file in files.sortedByDescending { it.lastModified() }) {
            try {
                if (result != null || file.length() !in 1..2_097_152L) continue
                if (file == jvm) {
                    result = JSONObject(file.readText()).toString()
                } else {
                    file.bufferedReader().use { reader ->
                        reader.readLine() // envelope header
                        val header = JSONObject(reader.readLine() ?: return@use)
                        if (header.optString("type") != "event") return@use
                        val event = JSONObject(reader.readLine() ?: return@use)
                        if (event.optString("level") != "fatal") return@use
                        val exception = event.getJSONObject("exception").getJSONArray("values").getJSONObject(0)
                        result = JSONObject().put("platform", "native")
                            .put("timestamp", event.optString("timestamp"))
                            .put("release", event.optString("release"))
                            .put("dist", event.optString("dist"))
                            .put("type", exception.optString("type"))
                            .put("frames", exception.optJSONObject("stacktrace")?.optJSONArray("frames"))
                            .put("images", event.optJSONObject("debug_meta")?.optJSONArray("images"))
                            .toString()
                    }
                }
            } catch (_: Exception) {
                // The process may have died before finishing the report.
            } finally {
                file.delete()
            }
        }
        return result
    }
}
