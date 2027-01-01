package app.altriayu.jellume

import android.content.Context
import android.media.MediaFormat
import android.os.Build
import android.os.Handler
import android.os.Looper
import android.view.Display
import androidx.media3.common.Format
import androidx.media3.common.MimeTypes
import androidx.media3.common.util.CodecSpecificDataUtil
import androidx.media3.common.util.UnstableApi
import androidx.media3.decoder.DecoderInputBuffer
import androidx.media3.decoder.ffmpeg.FfmpegAudioRenderer
import androidx.media3.decoder.ffmpeg.FfmpegLibrary
import androidx.media3.exoplayer.DefaultRenderersFactory
import androidx.media3.exoplayer.Renderer
import androidx.media3.exoplayer.audio.AudioRendererEventListener
import androidx.media3.exoplayer.audio.AudioSink
import androidx.media3.exoplayer.mediacodec.MediaCodecAdapter
import androidx.media3.exoplayer.mediacodec.MediaCodecInfo
import androidx.media3.exoplayer.mediacodec.MediaCodecSelector
import androidx.media3.exoplayer.text.TextOutput
import androidx.media3.exoplayer.video.MediaCodecVideoRenderer
import androidx.media3.exoplayer.video.VideoRendererEventListener
import java.io.IOException
import java.nio.ByteBuffer

@Suppress("DEPRECATION")
internal fun supportsDolbyDisplay(display: Display?): Boolean {
    if (display == null || Build.VERSION.SDK_INT < 24) return false
    return runCatching {
        val hdr = if (Build.VERSION.SDK_INT >= 34) display.mode.supportedHdrTypes
                  else display.hdrCapabilities.supportedHdrTypes
        Display.HdrCapabilities.HDR_TYPE_DOLBY_VISION in hdr
    }.getOrDefault(false)
}

// Media3 converts HEVC samples to Annex B. Check the start code, the type-62
// NAL header and the RPU prefix. Absolute reads preserve the codec's buffer.
// A bounded sample is evidence of presence only. It cannot rule out an RPU
// elsewhere or establish how the panel applied the metadata.
internal fun hasDolbyRpu(data: ByteBuffer): Boolean {
    val start = maxOf(data.position(), data.limit() - 32768)
    for (i in data.limit() - 6 downTo start) {
        if (data.get(i + 3) == 0x7c.toByte() && data.get(i + 4) == 1.toByte() &&
            data.get(i + 5) == 0x19.toByte() && data.get(i + 2) == 1.toByte() &&
            data.get(i + 1) == 0.toByte() && data.get(i) == 0.toByte()
        ) return true
    }
    return false
}

/**
 * Media3 normally allows an HEVC decoder for the compatible base layer.
 * The session already has an mpv fallback. Never count that base layer as DV.
 */
@androidx.annotation.OptIn(UnstableApi::class)
internal class DolbyRenderers(context: Context, private val television: Boolean) :
    DefaultRenderersFactory(context) {
    @Volatile var subtitleDelayUs = 0L
    @Volatile var profile = 0
        private set
    @Volatile var rpuSeen = false
        private set
    @Volatile var bt2020Pq = false
        private set

    init {
        setMediaCodecSelector { mime, secure, tunnel ->
            when {
                !MimeTypes.isVideo(mime) ->
                    MediaCodecSelector.DEFAULT.getDecoderInfos(mime, secure, tunnel)
                mime != MimeTypes.VIDEO_DOLBY_VISION || secure || tunnel -> emptyList()
                else -> MediaCodecSelector.DEFAULT.getDecoderInfos(mime, false, false)
                    .filter { it.hardwareAccelerated && it.codecMimeType == mime }
            }
        }
    }

    override fun getCodecAdapterFactory(): MediaCodecAdapter.Factory {
        val base = super.getCodecAdapterFactory()
        return MediaCodecAdapter.Factory { config ->
            if (!MimeTypes.isVideo(config.format.sampleMimeType)) {
                return@Factory base.createAdapter(config)
            }
            // Use the profile parsed from dvcC/dvvC, not the server's label.
            val fmt = config.mediaFormat
            val level = CodecSpecificDataUtil.getCodecProfileAndLevel(config.format)
            if (level == null || config.format.sampleMimeType != MimeTypes.VIDEO_DOLBY_VISION ||
                fmt.getString(MediaFormat.KEY_MIME) != MimeTypes.VIDEO_DOLBY_VISION ||
                config.crypto != null || config.surface == null
            ) throw IOException("Unsupported Dolby Vision configuration")
            val parsed = CodecSpecificDataUtil.dolbyVisionConstantToProfileNumber(level.first)
            if (parsed != 5 && parsed != 7 && parsed != 8) {
                throw IOException("Unsupported Dolby Vision profile")
            }
            fmt.setInteger(MediaFormat.KEY_PROFILE, level.first)
            fmt.setInteger(MediaFormat.KEY_LEVEL, level.second)
            base.createAdapter(config).also { profile = parsed }
        }
    }

    override fun buildVideoRenderers(
        context: Context,
        extensionRendererMode: Int,
        mediaCodecSelector: MediaCodecSelector,
        enableDecoderFallback: Boolean,
        eventHandler: Handler,
        eventListener: VideoRendererEventListener,
        allowedVideoJoiningTimeMs: Long,
        out: ArrayList<Renderer>,
    ) {
        val builder = MediaCodecVideoRenderer.Builder(context)
            .setCodecAdapterFactory(codecAdapterFactory)
            .setMediaCodecSelector(mediaCodecSelector)
            .setAllowedJoiningTimeMs(allowedVideoJoiningTimeMs)
            .setEnableDecoderFallback(enableDecoderFallback)
            .setEventHandler(eventHandler)
            .setEventListener(eventListener)
            .setMaxDroppedFramesToNotify(50)
        out.add(object : MediaCodecVideoRenderer(builder) {
            private var samples = 0

            override fun getDecoderInfos(
                selector: MediaCodecSelector,
                format: Format,
                requiresSecureDecoder: Boolean,
            ): List<MediaCodecInfo> {
                val codecs = super.getDecoderInfos(selector, format, requiresSecureDecoder)
                if (!television || format.sampleMimeType != MimeTypes.VIDEO_DOLBY_VISION) return codecs
                // Some TVs expose separate components for each DV profile.
                // Never give a Profile 7 access unit to a Profile 5/8 codec.
                val required = CodecSpecificDataUtil.getCodecProfileAndLevel(format)
                    ?: return emptyList()
                return codecs.filter { codec ->
                    codec.profileLevels.any { it.profile == required.first && it.level >= required.second }
                }
            }

            override fun onQueueInputBuffer(buffer: DecoderInputBuffer) {
                super.onQueueInputBuffer(buffer)
                if (!rpuSeen && samples < 8) {
                    samples++
                    rpuSeen = buffer.data?.let(::hasDolbyRpu) == true
                }
            }

            override fun onOutputFormatChanged(format: Format, mediaFormat: MediaFormat?) {
                super.onOutputFormatChanged(format, mediaFormat)
                // Only report color data supplied by the decoder, never the
                // values from the catalog or the container's input format.
                bt2020Pq = runCatching {
                    mediaFormat?.getInteger(MediaFormat.KEY_COLOR_STANDARD) ==
                        MediaFormat.COLOR_STANDARD_BT2020 &&
                        mediaFormat.getInteger(MediaFormat.KEY_COLOR_TRANSFER) ==
                        MediaFormat.COLOR_TRANSFER_ST2084
                }.getOrDefault(false)
            }
        })
    }

    override fun buildAudioRenderers(
        context: Context,
        extensionRendererMode: Int,
        mediaCodecSelector: MediaCodecSelector,
        enableDecoderFallback: Boolean,
        audioSink: AudioSink,
        eventHandler: Handler,
        eventListener: AudioRendererEventListener,
        out: ArrayList<Renderer>,
    ) {
        // Prefer the normal platform audio renderer. TrueHD and other
        // unsupported tracks can be decoded to PCM on the same ExoPlayer
        // clock, leaving the video renderer and its Dolby surface intact.
        super.buildAudioRenderers(
            context, extensionRendererMode, mediaCodecSelector, enableDecoderFallback,
            audioSink, eventHandler, eventListener, out,
        )
        if (Build.VERSION.SDK_INT >= 26 && FfmpegLibrary.isAvailable()) {
            out.add(FfmpegAudioRenderer(eventHandler, eventListener, audioSink))
        }
    }

    override fun buildTextRenderers(
        context: Context,
        output: TextOutput,
        outputLooper: Looper,
        extensionRendererMode: Int,
        out: ArrayList<Renderer>,
    ) {
        val renderers = arrayListOf<Renderer>()
        super.buildTextRenderers(context, output, outputLooper, extensionRendererMode, renderers)
        // Change only the cue clock. Encoded timestamps, audio and video stay aligned.
        for (text in renderers) out.add(object : Renderer by text {
            override fun render(positionUs: Long, elapsedRealtimeUs: Long) {
                text.render(positionUs - subtitleDelayUs, elapsedRealtimeUs)
            }
        })
    }
}
