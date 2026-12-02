package io.ente.photos

import android.os.Handler
import android.os.Looper
import android.os.SystemClock
import io.flutter.plugin.common.BinaryMessenger
import io.flutter.plugin.common.MethodCall
import io.flutter.plugin.common.MethodChannel
import java.nio.ByteBuffer
import java.util.concurrent.Executors

/**
 * Offline fork: decodes an image file to about the size of the screen and
 * gives the raw pixels to Flutter.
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
        // An animated file gives null: Flutter must play it itself.
        val decoded =
            ImageFileDecoder.decode(path, allowAnimated = false) { header ->
                ImageFileDecoder.sampleFor(maxOf(header.width, header.height), targetLongSide)
            } ?: return null
        val pixels = decoded.bitmap
        val bytes = ByteArray(pixels.byteCount)
        pixels.copyPixelsToBuffer(ByteBuffer.wrap(bytes))
        val reply =
            mapOf(
                "width" to pixels.width,
                "height" to pixels.height,
                "rowBytes" to pixels.rowBytes,
                "sample" to decoded.sample,
                "mimeType" to (decoded.header?.mimeType ?: ""),
                "decoder" to decoded.decoder,
                "note" to decoded.note,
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
