package io.ente.photos

import android.graphics.Bitmap
import android.graphics.ColorSpace
import android.graphics.ImageDecoder
import android.os.Handler
import android.os.Looper
import android.os.SystemClock
import io.flutter.plugin.common.BinaryMessenger
import io.flutter.plugin.common.MethodCall
import io.flutter.plugin.common.MethodChannel
import java.io.File
import java.nio.ByteBuffer
import java.util.concurrent.Executors

/**
 * Offline fork: decodes an image file to about the size of the screen with
 * the Android decoder and gives the raw pixels to Flutter.
 *
 * The Flutter engine decodes every pixel of the file (12 MP: 48 MB), which
 * took 0.5 to 0.8 s for a HEIC on the target phone. The viewer shows this
 * picture first and decodes the full file only when the user zooms.
 */
class ScreenImageDecoder : MethodChannel.MethodCallHandler {
    private val executor = Executors.newFixedThreadPool(3)
    private val main = Handler(Looper.getMainLooper())

    override fun onMethodCall(call: MethodCall, result: MethodChannel.Result) {
        if (call.method != "decode") {
            result.notImplemented()
            return
        }
        val path = call.argument<String>("path")
        val targetLongSide = call.argument<Int>("targetLongSide") ?: 2000
        if (path == null) {
            result.error("argument", "path is missing", null)
            return
        }
        executor.execute {
            try {
                val reply = decode(path, targetLongSide)
                main.post { result.success(reply) }
            } catch (e: Throwable) {
                main.post { result.error("decode", e.toString(), null) }
            }
        }
    }

    private fun decode(path: String, targetLongSide: Int): Map<String, Any>? {
        val start = SystemClock.elapsedRealtime()
        var sample = 1
        var animated = false
        var mimeType = ""
        val bitmap = ImageDecoder.decodeBitmap(ImageDecoder.createSource(File(path))) {
                decoder,
                info,
                _ ->
            animated = info.isAnimated
            mimeType = info.mimeType
            val longSide = maxOf(info.size.width, info.size.height)
            // The largest power of two that keeps the long side at or above
            // the target.
            while (longSide / (sample * 2) >= targetLongSide) {
                sample *= 2
            }
            decoder.setTargetSampleSize(sample)
            decoder.setTargetColorSpace(ColorSpace.get(ColorSpace.Named.SRGB))
            decoder.allocator = ImageDecoder.ALLOCATOR_SOFTWARE
            decoder.isMutableRequired = false
        }
        if (animated) {
            // Flutter must play an animated file itself.
            bitmap.recycle()
            return null
        }
        val pixels =
            if (bitmap.config == Bitmap.Config.ARGB_8888) {
                bitmap
            } else {
                val copy = bitmap.copy(Bitmap.Config.ARGB_8888, false)
                bitmap.recycle()
                copy
            }
        val bytes = ByteArray(pixels.byteCount)
        pixels.copyPixelsToBuffer(ByteBuffer.wrap(bytes))
        val reply =
            mapOf(
                "width" to pixels.width,
                "height" to pixels.height,
                "rowBytes" to pixels.rowBytes,
                "sample" to sample,
                "mimeType" to mimeType,
                "decodeMs" to (SystemClock.elapsedRealtime() - start).toInt(),
                "bytes" to bytes,
            )
        pixels.recycle()
        return reply
    }

    companion object {
        fun register(messenger: BinaryMessenger) {
            MethodChannel(messenger, "io.ente.photos/screen_image_decoder")
                .setMethodCallHandler(ScreenImageDecoder())
        }
    }
}
