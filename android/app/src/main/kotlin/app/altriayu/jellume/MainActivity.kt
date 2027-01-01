package app.altriayu.jellume

import java.io.File
import android.app.PendingIntent
import android.app.PictureInPictureParams
import android.app.PictureInPictureUiState
import android.app.RemoteAction
import android.content.BroadcastReceiver
import android.content.Context
import android.content.Intent
import android.content.IntentFilter
import android.content.pm.PackageManager
import android.content.res.Configuration
import android.media.AudioManager
import android.graphics.Rect
import android.graphics.drawable.Icon
import android.net.ConnectivityManager
import android.net.NetworkCapabilities
import android.os.BatteryManager
import android.os.Build
import android.os.StatFs
import android.util.Rational
import kotlin.math.roundToInt
import androidx.core.content.ContextCompat
import android.view.View
import android.view.KeyEvent
import io.flutter.embedding.android.FlutterActivity
import io.flutter.embedding.engine.FlutterEngine
import io.flutter.plugin.common.EventChannel
import io.flutter.plugin.common.MethodChannel
import org.json.JSONObject

class MainActivity : FlutterActivity() {
    private var exportResult: MethodChannel.Result? = null
    private var externalPlayerResult: MethodChannel.Result? = null
    private var exportFile: File? = null
    private var playbackChannel: MethodChannel? = null
    private var batteryChannel: EventChannel? = null
    private var batteryReceiver: BroadcastReceiver? = null
    private var active = false
    private var playing = false
    private var resumed = false
    private var stopped = true
    private var transitioning = false
    private var sequence = 0
    private var aspect = Rational(16, 9)
    private var receiverRegistered = false
    private val layoutListener = View.OnLayoutChangeListener { _, left, top, right, bottom, oldLeft, oldTop, oldRight, oldBottom ->
        if (active && (left != oldLeft || top != oldTop || right != oldRight || bottom != oldBottom)) updatePipParams()
    }
    private val toggleAction get() = "$packageName.PIP_TOGGLE"
    private val toggleReceiver = object : BroadcastReceiver() {
        override fun onReceive(context: Context?, intent: Intent?) {
            if (intent?.action == toggleAction && active && !stopped) {
                playbackChannel?.invokeMethod("togglePlayback", null)
            }
        }
    }

    private fun supportsPip() = Build.VERSION.SDK_INT >= Build.VERSION_CODES.O &&
        packageManager.hasSystemFeature(PackageManager.FEATURE_PICTURE_IN_PICTURE)

    internal fun isTelevision(): Boolean {
        val type = resources.configuration.uiMode and Configuration.UI_MODE_TYPE_MASK
        return type == Configuration.UI_MODE_TYPE_TELEVISION ||
            packageManager.hasSystemFeature(PackageManager.FEATURE_LEANBACK)
    }

    override fun getFlutterEngineFlags(): List<String> {
        val flags = super.getFlutterEngineFlags()
        if (!isTelevision()) return flags
        val useSkia = runCatching {
            val prefs = getSharedPreferences("FlutterSharedPreferences", Context.MODE_PRIVATE)
            val settings = prefs.getString("flutter.settings", null) ?: return flags
            JSONObject(settings).opt("tvSkia") == true
        }.getOrDefault(false)
        if (!useSkia) return flags
        return flags.filterNot { it.startsWith("--enable-impeller=") } + "--enable-impeller=false"
    }

    private fun activePlaybackTransport(): String? {
        if (isTelevision()) return null
        val manager = getSystemService(ConnectivityManager::class.java) ?: return null
        val network = manager.activeNetwork ?: return null
        val capabilities = manager.getNetworkCapabilities(network) ?: return null
        // Android can report the underlying Wi-Fi or cellular transport alongside VPN.
        if (capabilities.hasTransport(NetworkCapabilities.TRANSPORT_ETHERNET)) return null
        val wifi = capabilities.hasTransport(NetworkCapabilities.TRANSPORT_WIFI)
        val cellular = capabilities.hasTransport(NetworkCapabilities.TRANSPORT_CELLULAR)
        return when {
            wifi && !cellular -> "wifi"
            cellular && !wifi -> "cellular"
            else -> null
        }
    }

    private fun state() = mapOf(
        "sequence" to sequence,
        "supported" to supportsPip(),
        "pip" to (Build.VERSION.SDK_INT >= Build.VERSION_CODES.O && isInPictureInPictureMode),
        "transitioning" to transitioning,
        "stopped" to stopped,
        "active" to active,
        "playing" to playing,
    )

    private fun notifyState() {
        sequence++
        playbackChannel?.invokeMethod("state", state())
    }

    private fun batterySnapshot(intent: Intent?): Map<String, Any>? {
        if (intent == null) return null
        val level = intent.getIntExtra(BatteryManager.EXTRA_LEVEL, -1)
        val scale = intent.getIntExtra(BatteryManager.EXTRA_SCALE, -1)
        if (level < 0 || scale <= 0) return null
        val percent = ((level * 100.0) / scale).roundToInt().coerceIn(0, 100)
        val status = intent.getIntExtra(
            BatteryManager.EXTRA_STATUS,
            BatteryManager.BATTERY_STATUS_UNKNOWN,
        )
        val plugged = intent.getIntExtra(BatteryManager.EXTRA_PLUGGED, 0)
        val charging = status == BatteryManager.BATTERY_STATUS_CHARGING ||
            (status == BatteryManager.BATTERY_STATUS_FULL && plugged != 0)
        return mapOf(
            "level" to percent,
            "charging" to charging,
        )
    }

    private fun unregisterBatteryReceiver() {
        val current = batteryReceiver ?: return
        batteryReceiver = null
        try {
            unregisterReceiver(current)
        } catch (_: IllegalArgumentException) {
            // Receiver was already unregistered during teardown.
        }
    }

    internal fun openWebLink(link: android.net.Uri): Boolean {
        val intent = Intent(Intent.ACTION_VIEW, link)
        return try {
            // Package visibility can hide handlers that startActivity can launch.
            // Only TV needs to rule out the browser stub that just shows a toast.
            if (isTelevision()) {
                val handler = intent.resolveActivity(packageManager) ?: return false
                if (handler.packageName == "com.android.tv.frameworkpackagestubs") return false
            }
            startActivity(intent)
            true
        } catch (_: android.content.ActivityNotFoundException) {
            false
        } catch (_: SecurityException) {
            false
        }
    }

    override fun configureFlutterEngine(flutterEngine: FlutterEngine) {
        super.configureFlutterEngine(flutterEngine)
        registerDistribution(flutterEngine.dartExecutor.binaryMessenger)
        if (isTelevision()) {
            flutterEngine.platformViewsController.registry.registerViewFactory(
                TvVideoSurfaceFactory.TYPE,
                TvVideoSurfaceFactory(flutterEngine.dartExecutor.binaryMessenger),
            )
        }
        flutterEngine.platformViewsController.registry.registerViewFactory(
            DolbyVideoFactory.TYPE,
            DolbyVideoFactory(flutterEngine.dartExecutor.binaryMessenger, isTelevision()),
        )
        MethodChannel(flutterEngine.dartExecutor.binaryMessenger, "app.altriayu.jellume/device")
            .setMethodCallHandler { call, result ->
                if (call.method == "startCrashRecording") {
                    result.success(LocalCrashRecording.start(applicationContext))
                } else if (call.method == "isTelevision") {
                    result.success(isTelevision())
                } else if (call.method == "dolbyVisionDisplay") {
                    result.success(supportsDolbyDisplay(window.decorView.display))
                } else if (call.method == "playbackEnvironment") {
                    result.success(applicationContext.playbackEnvironment())
                } else if (call.method == "appInfo") {
                    @Suppress("DEPRECATION")
                    val info = packageManager.getPackageInfo(packageName, 0)
                    val build = androidx.core.content.pm.PackageInfoCompat.getLongVersionCode(info)
                    val device = if (isTelevision()) runCatching {
                        android.provider.Settings.Global.getString(contentResolver, "device_name")
                    }.getOrNull() ?: Build.MODEL else Build.MODEL
                    result.success(mapOf("version" to info.versionName, "build" to build.toString(), "device" to device))
                } else if (call.method == "openLegalPage") {
                    val url = call.arguments as? String
                    result.success(
                        url != null && url in setOf(
                            "https://jellume.altriayu.uk/privacy",
                            "https://jellume.altriayu.uk/terms"
                        ) && openWebLink(android.net.Uri.parse(url))
                    )
                } else if (call.method == "openRepository" || call.method == "openDiscussion" || call.method == "openTraktActivation") {
                    val link = if (call.method == "openRepository") {
                        android.net.Uri.parse("https://github.com/eater-altria/Jellume")
                    } else if (call.method == "openDiscussion") {
                        android.net.Uri.parse("https://t.me/AltriaJellume")
                    } else {
                        val url = android.net.Uri.parse(call.arguments as? String ?: "")
                        if (isTelevision() || url.scheme != "https" ||
                            url.encodedAuthority !in setOf("auth.trakt.tv", "trakt.tv", "app.trakt.tv")) {
                            result.success(false)
                            return@setMethodCallHandler
                        }
                        url
                    }
                    result.success(openWebLink(link))
                } else {
                    result.notImplemented()
                }
            }
        MethodChannel(flutterEngine.dartExecutor.binaryMessenger, "app.altriayu.jellume/playback_network")
            .setMethodCallHandler { call, result ->
                if (call.method == "activeTransport") {
                    result.success(activePlaybackTransport())
                } else {
                    result.notImplemented()
                }
            }
        MethodChannel(flutterEngine.dartExecutor.binaryMessenger, "app.altriayu.jellume/poster_export")
            .setMethodCallHandler { call, result ->
                if (call.method != "save") {
                    result.notImplemented()
                } else if (exportResult != null) {
                    result.error("busy", null, null)
                } else {
                    try {
                        val file = File(requireNotNull(call.argument<String>("path")))
                        require(file.isFile)
                        exportFile = file
                        exportResult = result
                        startActivityForResult(Intent(Intent.ACTION_CREATE_DOCUMENT).apply {
                            addCategory(Intent.CATEGORY_OPENABLE)
                            type = call.argument<String>("mime")
                            putExtra(Intent.EXTRA_TITLE, file.name)
                        }, POSTER_EXPORT)
                    } catch (_: Exception) {
                        exportFile = null
                        exportResult = null
                        result.error("export", null, null)
                    }
                }
            }
        MethodChannel(flutterEngine.dartExecutor.binaryMessenger, "app.altriayu.jellume/external_player")
            .setMethodCallHandler { call, result ->
                if (call.method != "play") {
                    result.notImplemented()
                } else if (externalPlayerResult != null) {
                    result.error("busy", null, null)
                } else {
                    playExternal(call, result)
                }
            }
        MethodChannel(flutterEngine.dartExecutor.binaryMessenger, "app.altriayu.jellume/storage")
            .setMethodCallHandler { call, result ->
                if (call.method != "availableBytes") {
                    result.notImplemented()
                } else {
                    val path = call.argument<String>("path")
                    if (path.isNullOrEmpty()) {
                        result.success(null)
                    } else {
                        try {
                            result.success(StatFs(path).availableBytes)
                        } catch (_: Exception) {
                            result.success(null)
                        }
                    }
                }
            }
        playbackChannel = MethodChannel(
            flutterEngine.dartExecutor.binaryMessenger,
            "app.altriayu.jellume/playback_window",
        ).also { channel ->
            channel.setMethodCallHandler { call, result ->
                when (call.method) {
                    "state" -> result.success(state())
                    "configure" -> {
                        active = call.argument<Boolean>("active") == true
                        updateBrowsingRefreshRate()
                        volumeControlStream = if (active) AudioManager.STREAM_MUSIC else AudioManager.USE_DEFAULT_STREAM_TYPE
                        playing = call.argument<Boolean>("playing") == true
                        val width = call.argument<Int>("width") ?: 16
                        val height = call.argument<Int>("height") ?: 9
                        // Android accepts only ratios in [1 / 2.39, 2.39].
                        val ratio = if (width > 0 && height > 0) width.toDouble() / height else 16.0 / 9
                        aspect = when {
                            ratio < 1.0 / 2.39 -> Rational(100, 239)
                            ratio > 2.39 -> Rational(239, 100)
                            width > 0 && height > 0 -> Rational(width, height)
                            else -> Rational(16, 9)
                        }
                        updatePipParams()
                        result.success(null)
                    }
                    "enter" -> result.success(enterPip())
                    else -> result.notImplemented()
                }
            }
        }
        batteryChannel = EventChannel(
            flutterEngine.dartExecutor.binaryMessenger,
            "app.altriayu.jellume/battery",
        ).also { channel ->
            channel.setStreamHandler(object : EventChannel.StreamHandler {
                override fun onListen(arguments: Any?, events: EventChannel.EventSink?) {
                    unregisterBatteryReceiver()
                    val sink = events ?: return
                    val receiver = object : BroadcastReceiver() {
                        override fun onReceive(context: Context?, intent: Intent?) {
                            sink.success(batterySnapshot(intent))
                        }
                    }
                    val sticky = ContextCompat.registerReceiver(
                        this@MainActivity,
                        receiver,
                        IntentFilter(Intent.ACTION_BATTERY_CHANGED),
                        ContextCompat.RECEIVER_NOT_EXPORTED,
                    )
                    batteryReceiver = receiver
                    if (sticky != null) {
                        sink.success(batterySnapshot(sticky))
                    }
                }

                override fun onCancel(arguments: Any?) {
                    unregisterBatteryReceiver()
                }
            })
        }
        val filter = IntentFilter(toggleAction)
        ContextCompat.registerReceiver(this, toggleReceiver, filter, ContextCompat.RECEIVER_NOT_EXPORTED)
        receiverRegistered = true
        window.decorView.addOnLayoutChangeListener(layoutListener)
    }

    // Extras follow the protocol DV Player implements (PlayerActivity
    // openVideoIntent/finish): title, position (int ms), return_result,
    // headers (String[] of "Name: value"), subs/subs.enable (Uri arrays),
    // subs.name (String[]); the result carries position/duration/end_by.
    // Credentials travel in headers only, never in the URL or logs.
    private fun playExternal(
        call: io.flutter.plugin.common.MethodCall,
        result: MethodChannel.Result,
    ) {
        val url = call.argument<String>("url")
        val uri = url?.let { android.net.Uri.parse(it) }
        if (uri == null || (uri.scheme != "http" && uri.scheme != "https")) {
            result.error("unavailable", null, null)
            return
        }
        val view = Intent(Intent.ACTION_VIEW).apply {
            setDataAndType(uri, "video/*")
            addCategory(Intent.CATEGORY_DEFAULT)
            call.argument<String>("title")?.let { putExtra("title", it) }
            putExtra("position", call.argument<Int>("positionMs") ?: 0)
            putExtra("return_result", true)
            call.argument<List<String>>("headers")?.let {
                if (it.isNotEmpty()) putExtra("headers", it.toTypedArray())
            }
            val subtitles = call.argument<List<Map<String, Any?>>>("subtitles")
                .orEmpty()
                .filter { (it["url"] as? String)?.isNotEmpty() == true }
            if (subtitles.isNotEmpty()) {
                putExtra(
                    "subs",
                    subtitles.map { android.net.Uri.parse(it["url"] as String) }
                        .toTypedArray(),
                )
                putExtra(
                    "subs.name",
                    subtitles.map { it["name"] as? String ?: "" }.toTypedArray(),
                )
                val enabled = subtitles.filter { it["enabled"] == true }
                if (enabled.isNotEmpty()) {
                    putExtra(
                        "subs.enable",
                        enabled.map { android.net.Uri.parse(it["url"] as String) }
                            .toTypedArray(),
                    )
                }
            }
            addFlags(Intent.FLAG_GRANT_READ_URI_PERMISSION)
        }
        // Exclude ourselves: Jellume must not appear as its own external
        // player. A chosen default handler opens directly; otherwise the
        // system chooser lets the user pick (and set a default).
        val handlers = packageManager.queryIntentActivities(
            view,
            PackageManager.MATCH_DEFAULT_ONLY,
        ).filter { it.activityInfo.packageName != packageName }
        if (handlers.isEmpty()) {
            result.error("no_player", null, null)
            return
        }
        val resolved = view.resolveActivity(packageManager)
        val target = if (resolved != null &&
            resolved.packageName != packageName &&
            resolved.packageName != "android" &&
            !resolved.className.contains("ResolverActivity")
        ) {
            view
        } else {
            Intent.createChooser(view, call.argument<String>("title"))
        }
        externalPlayerResult = result
        try {
            startActivityForResult(target, EXTERNAL_PLAYER)
        } catch (_: android.content.ActivityNotFoundException) {
            externalPlayerResult = null
            result.error("no_player", null, null)
        } catch (_: SecurityException) {
            externalPlayerResult = null
            result.error("unavailable", null, null)
        }
    }

    private companion object {
        const val POSTER_EXPORT = 4711
        const val EXTERNAL_PLAYER = 4712
    }

    @Deprecated("Activity result forwarded from FlutterActivity")
    override fun onActivityResult(requestCode: Int, resultCode: Int, data: Intent?) {
        if (requestCode == EXTERNAL_PLAYER) {
            val result = externalPlayerResult
            externalPlayerResult = null
            if (result == null) return
            // A player that returns nothing still counts as handled; the
            // Dart side keeps the previous progress in that case.
            result.success(
                mapOf(
                    "position" to data?.takeIf { it.hasExtra("position") }
                        ?.getIntExtra("position", -1)?.takeIf { it >= 0 },
                    "duration" to data?.takeIf { it.hasExtra("duration") }
                        ?.getIntExtra("duration", -1)?.takeIf { it > 0 },
                    "endBy" to data?.getStringExtra("end_by"),
                ),
            )
            return
        }
        if (requestCode != POSTER_EXPORT) {
            super.onActivityResult(requestCode, resultCode, data)
            return
        }
        val result = exportResult ?: return
        val file = exportFile
        val destination = data?.data
        exportResult = null
        exportFile = null
        if (resultCode != RESULT_OK || destination == null || file == null) {
            result.success(false)
            return
        }
        Thread {
            try {
                requireNotNull(contentResolver.openOutputStream(destination, "wt")).use { output ->
                    file.inputStream().use { input -> input.copyTo(output) }
                }
                runOnUiThread { result.success(true) }
            } catch (_: Exception) {
                runOnUiThread { result.error("export", null, null) }
            }
        }.start()
    }

    private fun pipParams(): PictureInPictureParams {
        val builder = PictureInPictureParams.Builder().setAspectRatio(aspect)
        val bounds = Rect()
        window.decorView.getGlobalVisibleRect(bounds)
        // The video uses BoxFit.contain over the entire playback page.
        if (!bounds.isEmpty) {
            val ratio = aspect.toFloat()
            if (bounds.width().toFloat() / bounds.height() > ratio) {
                val inset = ((bounds.width() - bounds.height() * ratio) / 2).toInt()
                bounds.inset(inset, 0)
            } else {
                val inset = ((bounds.height() - bounds.width() / ratio) / 2).toInt()
                bounds.inset(0, inset)
            }
            builder.setSourceRectHint(bounds)
        }
        if (active) {
            val intent = PendingIntent.getBroadcast(
                this, 0, Intent(toggleAction).setPackage(packageName),
                PendingIntent.FLAG_UPDATE_CURRENT or PendingIntent.FLAG_IMMUTABLE,
            )
            val title = getString(if (playing) R.string.pip_pause else R.string.pip_play)
            builder.setActions(listOf(RemoteAction(
                Icon.createWithResource(this, if (playing) android.R.drawable.ic_media_pause else android.R.drawable.ic_media_play),
                title, title, intent,
            )))
        } else {
            builder.setActions(emptyList())
        }
        if (Build.VERSION.SDK_INT >= Build.VERSION_CODES.S) {
            builder.setAutoEnterEnabled(false)
        }
        return builder.build()
    }

    private fun updatePipParams() {
        if (!supportsPip()) return
        try {
            setPictureInPictureParams(pipParams())
        } catch (_: IllegalArgumentException) {
            // A device may reject the current bounds while resizing.
        } catch (_: IllegalStateException) {
            // PiP can be disabled by device policy or the current window mode.
        }
    }

    private fun enterPip(): Boolean {
        if (!supportsPip() || !active || stopped) return false
        if (isInPictureInPictureMode) return true
        return try {
            enterPictureInPictureMode(pipParams())
        } catch (_: IllegalStateException) {
            false
        } catch (_: IllegalArgumentException) {
            false
        }
    }

    override fun dispatchKeyEvent(event: KeyEvent): Boolean {
        if (active && (event.keyCode == KeyEvent.KEYCODE_VOLUME_UP || event.keyCode == KeyEvent.KEYCODE_VOLUME_DOWN)) {
            // Handle media keys before Flutter's keyboard pipeline can consume
            // them. Keep the OS media stream, step sizes and volume panel.
            if (event.action == KeyEvent.ACTION_DOWN && !event.isCanceled) {
                val audio = getSystemService(Context.AUDIO_SERVICE) as AudioManager
                val direction = if (event.keyCode == KeyEvent.KEYCODE_VOLUME_UP) AudioManager.ADJUST_RAISE else AudioManager.ADJUST_LOWER
                audio.adjustStreamVolume(AudioManager.STREAM_MUSIC, direction, AudioManager.FLAG_SHOW_UI)
            }
            return true
        }
        return super.dispatchKeyEvent(event)
    }

    private fun updateBrowsingRefreshRate(focused: Boolean = hasWindowFocus()) {
        if (Build.VERSION.SDK_INT != Build.VERSION_CODES.UPSIDE_DOWN_CAKE) return
        val rate = if (resumed && focused && !stopped && !active && !isInPictureInPictureMode) {
            val screen = display
            val mode = screen?.mode
            if (screen == null || mode == null) 0f else screen.supportedModes
                .filter { it.physicalWidth == mode.physicalWidth && it.physicalHeight == mode.physicalHeight }
                .maxOfOrNull { it.refreshRate } ?: 0f
        } else 0f
        val attrs = window.attributes
        if (attrs.preferredRefreshRate == rate) return
        attrs.preferredRefreshRate = rate
        window.attributes = attrs
    }

    override fun onResume() {
        super.onResume()
        resumed = true
        updateBrowsingRefreshRate()
    }

    override fun onPause() {
        resumed = false
        updateBrowsingRefreshRate()
        super.onPause()
    }

    override fun onWindowFocusChanged(hasFocus: Boolean) {
        super.onWindowFocusChanged(hasFocus)
        updateBrowsingRefreshRate(hasFocus)
    }

    override fun onStart() {
        super.onStart()
        stopped = false
        notifyState()
        updatePipParams()
    }

    override fun onStop() {
        stopped = true
        updateBrowsingRefreshRate()
        transitioning = false
        notifyState()
        updatePipParams()
        super.onStop()
    }

    override fun onPictureInPictureModeChanged(inPip: Boolean, config: Configuration) {
        super.onPictureInPictureModeChanged(inPip, config)
        updateBrowsingRefreshRate()
        transitioning = false
        notifyState()
    }

    override fun onPictureInPictureUiStateChanged(pipState: PictureInPictureUiState) {
        super.onPictureInPictureUiStateChanged(pipState)
        if (Build.VERSION.SDK_INT >= Build.VERSION_CODES.VANILLA_ICE_CREAM) {
            transitioning = pipState.isTransitioningToPip
            notifyState()
        }
    }

    override fun onDestroy() {
        window.decorView.removeOnLayoutChangeListener(layoutListener)
        if (receiverRegistered) unregisterReceiver(toggleReceiver)
        unregisterBatteryReceiver()
        batteryChannel?.setStreamHandler(null)
        batteryChannel = null
        playbackChannel?.setMethodCallHandler(null)
        playbackChannel = null
        super.onDestroy()
    }
}
