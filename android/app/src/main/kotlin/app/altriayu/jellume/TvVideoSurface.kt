package app.altriayu.jellume

import android.content.Context
import android.view.SurfaceHolder
import android.view.SurfaceView
import com.alexmercerind.mediakitandroidhelper.MediaKitAndroidHelper
import io.flutter.plugin.common.BinaryMessenger
import io.flutter.plugin.common.MethodChannel
import io.flutter.plugin.common.StandardMessageCodec
import io.flutter.plugin.platform.PlatformView
import io.flutter.plugin.platform.PlatformViewFactory

internal class TvVideoSurfaceFactory(private val messenger: BinaryMessenger) :
    PlatformViewFactory(StandardMessageCodec.INSTANCE) {
    companion object {
        const val TYPE = "app.altriayu.jellume/tv_video"
    }

    override fun create(context: Context, viewId: Int, args: Any?): PlatformView {
        val size = args as List<*>
        return TvVideoSurface(
            context, MethodChannel(messenger, "$TYPE/$viewId"), size[0] as Int, size[1] as Int,
        )
    }
}

private class TvVideoSurface(
    context: Context,
    private val channel: MethodChannel,
    width: Int,
    height: Int,
) : PlatformView, SurfaceHolder.Callback {
    private val view = SurfaceView(context).apply {
        isFocusable = false
        importantForAccessibility = SurfaceView.IMPORTANT_FOR_ACCESSIBILITY_NO
        holder.setFixedSize(width, height)
        holder.addCallback(this@TvVideoSurface)
    }

    override fun getView() = view

    override fun surfaceCreated(holder: SurfaceHolder) {
        val ref = MediaKitAndroidHelper.newGlobalObjectRef(holder.surface)
        // Dart replies only after mpv has relinquished this specific Surface.
        // surfaceDestroyed can arrive while the decoder is still using it.
        channel.invokeMethod("attach", ref, object : MethodChannel.Result {
            private fun release() {
                if (ref != 0L) MediaKitAndroidHelper.deleteGlobalObjectRef(ref)
            }
            override fun success(result: Any?) = release()
            override fun error(code: String, message: String?, details: Any?) = release()
            override fun notImplemented() = release()
        })
    }

    override fun surfaceChanged(holder: SurfaceHolder, format: Int, width: Int, height: Int) = Unit

    override fun surfaceDestroyed(holder: SurfaceHolder) {
        channel.invokeMethod("lost", null)
    }

    override fun dispose() {
        view.holder.removeCallback(this)
    }
}
