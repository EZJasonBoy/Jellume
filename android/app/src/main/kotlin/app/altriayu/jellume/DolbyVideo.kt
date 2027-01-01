package app.altriayu.jellume

import android.content.Context
import android.graphics.Bitmap
import android.net.Uri
import android.os.Build
import android.os.Handler
import android.os.Looper
import android.util.Log
import android.view.PixelCopy
import android.view.SurfaceView
import android.widget.FrameLayout
import androidx.media3.common.C
import androidx.media3.common.MediaItem
import androidx.media3.common.MimeTypes
import androidx.media3.common.PlaybackException
import androidx.media3.common.Player
import androidx.media3.common.TrackSelectionOverride
import androidx.media3.common.Tracks
import androidx.media3.common.text.CueGroup
import androidx.media3.common.util.UnstableApi
import androidx.media3.datasource.DefaultHttpDataSource
import androidx.media3.exoplayer.DefaultLoadControl
import androidx.media3.exoplayer.ExoPlayer
import androidx.media3.exoplayer.analytics.AnalyticsListener
import androidx.media3.exoplayer.source.ProgressiveMediaSource
import androidx.media3.exoplayer.upstream.DefaultLoadErrorHandlingPolicy
import androidx.media3.exoplayer.upstream.LoadErrorHandlingPolicy
import androidx.media3.ui.SubtitleView
import io.flutter.plugin.common.BinaryMessenger
import io.flutter.plugin.common.MethodCall
import io.flutter.plugin.common.MethodChannel
import io.flutter.plugin.common.StandardMessageCodec
import io.flutter.plugin.platform.PlatformView
import io.flutter.plugin.platform.PlatformViewFactory
import java.io.ByteArrayOutputStream
import kotlin.math.roundToInt

internal class DolbyVideoFactory(
    private val messenger: BinaryMessenger,
    private val television: Boolean,
) :
    PlatformViewFactory(StandardMessageCodec.INSTANCE) {
    companion object {
        const val TYPE = "app.altriayu.jellume/dolby_video"
    }

    override fun create(context: Context, viewId: Int, args: Any?): PlatformView =
        DolbyVideo(context, MethodChannel(messenger, "$TYPE/$viewId"), television)
}

/** A single original file, decoder and SurfaceView. Dart owns the playback session. */
@androidx.annotation.OptIn(UnstableApi::class)
private class DolbyVideo(context: Context, private val channel: MethodChannel, private val television: Boolean) :
    PlatformView, Player.Listener, MethodChannel.MethodCallHandler {
    private val surface = SurfaceView(context).apply {
        isFocusable = false
        if (Build.VERSION.SDK_INT >= 34) {
            setSurfaceLifecycle(SurfaceView.SURFACE_LIFECYCLE_FOLLOWS_ATTACHMENT)
        }
    }
    private val subtitles = SubtitleView(context)
    private val root = FrameLayout(context).apply {
        importantForAccessibility = FrameLayout.IMPORTANT_FOR_ACCESSIBILITY_NO_HIDE_DESCENDANTS
        addView(surface)
        addView(subtitles)
    }
    private val callbacks = Handler(Looper.getMainLooper())
    private val renderers = DolbyRenderers(context, television)
    private var player: ExoPlayer? = null
    private var started = false
    private var rendered = false
    private var decoder: String? = null
    private var audioDecoder: String? = null
    private var reportedAudio = false
    private var failed = false
    private var disposed = false
    private val tick = object : Runnable {
        override fun run() {
            val p = player ?: return
            if (!started || failed) return
            if (!reportedAudio && audioDecoder != null && p.audioFormat != null &&
                (p.audioDecoderCounters?.renderedOutputBufferCount ?: 0) > 0
            ) {
                reportedAudio = true
                logAudio("rendered")
            }
            channel.invokeMethod("state", state(p))
            if (p.isPlaying || p.playbackState == Player.STATE_BUFFERING) {
                callbacks.postDelayed(this, 100)
            }
        }
    }

    init {
        channel.setMethodCallHandler(this)
    }

    override fun getView() = root

    override fun onMethodCall(call: MethodCall, result: MethodChannel.Result) {
        val p = player
        try {
            when (call.method) {
                "stop" -> release()
                "open" -> open(call)
                else -> {
                    if (p == null || disposed || failed) return result.error("closed", null, null)
                    val value = call.arguments
                    when (call.method) {
                        "play" -> {
                            if (p.playbackState == Player.STATE_ENDED) p.seekTo(0)
                            p.play()
                        }
                        "pause" -> p.pause()
                        "seek" -> p.seekTo((value as Number).toLong().coerceAtLeast(0))
                        "speed" -> p.setPlaybackSpeed((value as Number).toFloat())
                        "volume" -> p.volume = (value as Number).toFloat().coerceIn(0f, 1f)
                        "audio" -> select(p, C.TRACK_TYPE_AUDIO, value as String)
                        "subtitle" -> select(p, C.TRACK_TYPE_TEXT, value as String)
                        "delay" -> {
                            renderers.subtitleDelayUs = (value as Number).toLong() * 1000
                            if (p.currentTracks.isTypeSelected(C.TRACK_TYPE_TEXT)) {
                                p.seekTo(p.currentPosition)
                            }
                        }
                        "screenshot" -> return capture(p, value == "image/png", result)
                        else -> return result.notImplemented()
                    }
                    // Let Dart report the confirmed play/pause and seek state
                    // immediately, before the next periodic clock message.
                    if (call.method == "play" || call.method == "pause" || call.method == "seek") {
                        return result.success(state(p))
                    }
                }
            }
            result.success(null)
        } catch (_: Exception) {
            result.error(if (call.method == "open") "open" else "control", null, null)
        }
    }

    private fun open(call: MethodCall) {
        check(!disposed && player == null)
        if (television) {
            // The TV's Flutter window can be 1080p on a 4K panel.
            val width = call.argument<Int>("width") ?: 0
            val height = call.argument<Int>("height") ?: 0
            if (width in 1..4096 && height in 1..2160) surface.holder.setFixedSize(width, height)
        }
        val uri = Uri.parse(call.argument<String>("url")!!)
        // The authenticated request and all redirects stay in MediaRelay.
        require(uri.scheme == "http" && uri.host == "127.0.0.1" && uri.port in 1..65535 &&
            uri.encodedAuthority == "127.0.0.1:${uri.port}" && uri.query == null &&
            uri.fragment == null &&
            uri.encodedPath?.matches(Regex("/[a-f0-9-]{36}/video[.](mkv|mp4|mov|m4v|bin)")) == true)
        val factory = DefaultHttpDataSource.Factory()
            .setConnectTimeoutMs(5000)
            .setReadTimeoutMs(45000)
        // The relay owns range recovery and the authentication boundary.
        // A zero minimum retry count alone still schedules one immediate GET.
        val policy = object : DefaultLoadErrorHandlingPolicy(0) {
            override fun getRetryDelayMsFor(info: LoadErrorHandlingPolicy.LoadErrorInfo) = C.TIME_UNSET
        }
        val source = ProgressiveMediaSource.Factory(factory)
            .setLoadErrorHandlingPolicy(policy)
            .createMediaSource(MediaItem.fromUri(uri))
        // The existing mpv disk budget may exceed Int.MAX_VALUE. Apply the
        // memory limit before narrowing the value received from Dart.
        val bytes = call.argument<Number>("bufferBytes")!!.toLong()
        val control = DefaultLoadControl.Builder()
            .setTargetBufferBytes(bytes.coerceIn(1024L * 1024, 128L * 1024 * 1024).toInt())
            .setBufferDurationsMs(15000, 50000, 1500, 3000)
            .build()
        val p = ExoPlayer.Builder(root.context, renderers)
            .setUsePlatformDiagnostics(false)
            .setLoadControl(control)
            .build()
        player = p
        p.addListener(this)
        p.addAnalyticsListener(object : AnalyticsListener {
            override fun onVideoDecoderInitialized(
                time: AnalyticsListener.EventTime, name: String, timestampMs: Long, durationMs: Long,
            ) {
                decoder = name
                publish()
            }

            override fun onAudioDecoderInitialized(
                time: AnalyticsListener.EventTime, name: String, timestampMs: Long, durationMs: Long,
            ) {
                audioDecoder = if (name.startsWith("ffmpeg", ignoreCase = true)) "ffmpeg" else "platform"
                reportedAudio = false
            }

            override fun onAudioPositionAdvancing(time: AnalyticsListener.EventTime, startMs: Long) {
                logAudio("advancing")
            }
        })
        p.setVideoSurfaceView(surface)
        p.setMediaSource(source, call.argument<Number>("startMs")!!.toLong().coerceAtLeast(0))
        // Prime the actual output before starting audio or reporting success.
        p.prepare()
    }

    private fun logAudio(event: String) {
        val p = player ?: return
        val mime = p.audioFormat?.sampleMimeType?.takeIf {
            it.matches(Regex("audio/[A-Za-z0-9._-]{1,48}"))
        } ?: "unknown"
        Log.i("JellumeVideo", "audio=$event mime=$mime decoder=${audioDecoder ?: "unknown"}")
    }

    private fun state(p: ExoPlayer) = mapOf(
        "position" to p.currentPosition.coerceAtLeast(0),
        "duration" to p.duration.coerceAtLeast(0),
        "buffer" to p.bufferedPosition.coerceAtLeast(0),
        "playing" to (p.playWhenReady && p.playbackState != Player.STATE_ENDED),
        "buffering" to (p.playbackState == Player.STATE_BUFFERING),
        "completed" to (p.playbackState == Player.STATE_ENDED),
        "rpu" to renderers.rpuSeen,
        "bt2020Pq" to renderers.bt2020Pq,
        "audioMime" to p.audioFormat?.sampleMimeType,
        "audioDecoder" to audioDecoder,
        "audioRendered" to (p.audioDecoderCounters?.renderedOutputBufferCount ?: 0),
    )

    override fun onEvents(player: Player, events: Player.Events) = publish()

    override fun onRenderedFirstFrame() {
        rendered = true
        publish()
    }

    private fun publish() {
        val p = player ?: return
        if (failed || disposed) return
        if (!started) {
            val tracks = p.currentTracks
            if (!tracks.isEmpty && !tracks.isTypeSelected(C.TRACK_TYPE_VIDEO)) {
                val identified = tracks.groups.any { group ->
                    group.type == C.TRACK_TYPE_VIDEO && (0 until group.length).any {
                        group.getTrackFormat(it).sampleMimeType == MimeTypes.VIDEO_DOLBY_VISION
                    }
                }
                return fail(if (identified) "video" else "format")
            }
            if (p.playbackState == Player.STATE_ENDED) return fail("empty")
            if (p.playbackState != Player.STATE_READY || !rendered || decoder == null ||
                p.videoSize.width <= 0 || p.videoSize.height <= 0 ||
                !surface.holder.surface.isValid
            ) return
            val format = p.videoFormat
            if (format?.sampleMimeType != MimeTypes.VIDEO_DOLBY_VISION || renderers.profile == 0) {
                return fail("format")
            }
            if (tracks.containsType(C.TRACK_TYPE_AUDIO) && !tracks.isTypeSelected(C.TRACK_TYPE_AUDIO)) {
                return fail("audio")
            }
            started = true
            val name = decoder?.takeIf { it.matches(Regex("[a-zA-Z0-9_.-]{1,120}")) } ?: "unknown"
            Log.i("JellumeVideo", "backend=media3 mime=video/dolby-vision decoder=$name " +
                "profile=${renderers.profile} surface=SurfaceView firstFrame=true " +
                "rpu=${renderers.rpuSeen} bt2020Pq=${renderers.bt2020Pq}")
            channel.invokeMethod("ready", state(p) + mapOf(
                "decoder" to name,
                "profile" to renderers.profile, "width" to p.videoSize.width,
                "height" to p.videoSize.height, "pixelRatio" to p.videoSize.pixelWidthHeightRatio,
                "audio" to trackList(p, C.TRACK_TYPE_AUDIO),
                "subtitles" to trackList(p, C.TRACK_TYPE_TEXT),
            ))
        }
        surface.keepScreenOn = p.playWhenReady && p.playbackState != Player.STATE_ENDED
        callbacks.removeCallbacks(tick)
        callbacks.post(tick)
    }

    override fun onCues(cues: CueGroup) {
        if (!disposed) subtitles.setCues(cues.cues)
    }

    override fun onPlayerError(error: PlaybackException) {
        fail(if (error.errorCode in 2000..2999) "network" else "decode")
    }

    private fun fail(reason: String) {
        if (failed || disposed) return
        failed = true
        callbacks.removeCallbacks(tick)
        channel.invokeMethod("failure", reason)
    }

    @Suppress("DEPRECATION")
    private fun options(p: ExoPlayer, type: Int): List<Pair<Tracks.Group, Int>> {
        // currentTracks groups by renderer (e.g. platform FLAC first,
        // FFmpeg TrueHD last). Persisted IDs are in original file order.
        val source = p.currentTrackGroups
        return p.currentTracks.groups.filter { it.type == type }
            .sortedBy { source.indexOf(it.mediaTrackGroup) }
            .flatMap { group -> (0 until group.length).map { group to it } }
    }

    private fun trackList(p: ExoPlayer, type: Int) = options(p, type).map { (group, i) ->
        val f = group.getTrackFormat(i)
        mapOf(
            "title" to f.label, "language" to f.language, "selected" to group.isTrackSelected(i),
            "supported" to group.isTrackSupported(i),
        )
    }

    private fun select(p: ExoPlayer, type: Int, id: String) {
        val params = p.trackSelectionParameters.buildUpon()
            .clearOverridesOfType(type).setTrackTypeDisabled(type, id == "no")
        if (id != "no" && id != "auto") {
            val (group, index) = options(p, type)[id.toInt() - 1]
            require(group.isTrackSupported(index))
            params.setOverrideForType(TrackSelectionOverride(group.mediaTrackGroup, index))
        }
        if (type == C.TRACK_TYPE_TEXT) subtitles.setCues(emptyList())
        p.trackSelectionParameters = params.build()
    }

    private fun capture(p: ExoPlayer, png: Boolean, result: MethodChannel.Result) {
        if (Build.VERSION.SDK_INT < 24 || !surface.holder.surface.isValid) return result.success(null)
        val size = p.videoSize
        if (size.width <= 0 || size.height <= 0) return result.success(null)
        val scale = minOf(1.0, 1920.0 / maxOf(size.width, size.height))
        val target = Bitmap.createBitmap((size.width * scale).roundToInt().coerceAtLeast(1),
            (size.height * scale).roundToInt().coerceAtLeast(1), Bitmap.Config.ARGB_8888)
        PixelCopy.request(surface, target, { code ->
            if (code != PixelCopy.SUCCESS || disposed) {
                target.recycle()
                result.success(null)
            } else {
                Thread {
                    val bytes = runCatching {
                        val output = ByteArrayOutputStream()
                        val fmt = if (png) Bitmap.CompressFormat.PNG else Bitmap.CompressFormat.JPEG
                        if (target.compress(fmt, 94, output)) output.toByteArray() else null
                    }.getOrNull()
                    target.recycle()
                    callbacks.post { result.success(if (disposed) null else bytes) }
                }.start()
            }
        }, callbacks)
    }

    private fun release() {
        callbacks.removeCallbacks(tick)
        surface.keepScreenOn = false
        val p = player ?: return
        player = null
        p.removeListener(this)
        p.release()
    }

    override fun dispose() {
        if (disposed) return
        if (player != null) fail("surface")
        disposed = true
        channel.setMethodCallHandler(null)
        release()
    }
}
