package io.ente.photos

import android.graphics.Bitmap
import android.graphics.BitmapFactory
import android.graphics.ColorSpace
import android.graphics.ImageDecoder
import android.graphics.Matrix
import android.media.ExifInterface
import android.os.Handler
import android.os.Looper
import android.os.SystemClock
import android.util.Log
import io.flutter.plugin.common.BinaryMessenger
import io.flutter.plugin.common.MethodCall
import io.flutter.plugin.common.MethodChannel
import java.io.File
import java.lang.reflect.Method
import java.nio.ByteBuffer
import java.util.concurrent.Executors

/**
 * Offline fork: decodes an image file to about the size of the screen with
 * the Android decoder and gives the raw pixels to Flutter.
 *
 * The Flutter engine decodes every pixel of the file (12 MP: 48 MB), which
 * took 0.5 to 0.8 s for a HEIC on the target phone. The viewer shows this
 * picture first and decodes the full file only when the user zooms.
 *
 * A HEIF or JPEG file goes to the Samsung system decoder first (the technique of
 * Samsung Gallery), then to the Android decoder.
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

    private class HeaderOnly(val width: Int, val height: Int, val mimeType: String, val animated: Boolean) :
        RuntimeException()

    /** Size (upright), type and animation flag from the Android decoder, with no pixel decode. */
    private fun readHeader(file: File): HeaderOnly? =
        try {
            ImageDecoder.decodeBitmap(ImageDecoder.createSource(file)) { _, info, _ ->
                throw HeaderOnly(info.size.width, info.size.height, info.mimeType, info.isAnimated)
            }
            null
        } catch (e: HeaderOnly) {
            e
        } catch (e: Throwable) {
            null
        }

    private fun sampleFor(longSide: Int, targetLongSide: Int): Int {
        // The largest power of two that keeps the long side at or above the
        // target.
        var sample = 1
        while (longSide / (sample * 2) >= targetLongSide) {
            sample *= 2
        }
        return sample
    }

    /**
     * The HEIF decoder of the Samsung system, the one that Samsung Gallery
     * uses (`SemHEIFCodec.decodeFile`). Null when the class is not there, the
     * call is refused, or the orientation of the result is not certain.
     */
    private fun decodeWithSamsung(
        method: Method?,
        path: String,
        header: HeaderOnly,
        sample: Int,
    ): Bitmap? {
        if (method == null) return null
        val options = BitmapFactory.Options()
        options.inSampleSize = sample
        options.inPreferredConfig = Bitmap.Config.ARGB_8888
        options.inPreferredColorSpace = ColorSpace.get(ColorSpace.Named.SRGB)
        val bitmap =
            try {
                method.invoke(null, path, options) as Bitmap?
            } catch (e: Throwable) {
                samsungNote = "call failed: ${e.cause ?: e}"
                null
            } ?: return null
        val orientation =
            try {
                ExifInterface(path).getAttributeInt(ExifInterface.TAG_ORIENTATION, 1)
            } catch (e: Throwable) {
                1
            }
        val uprightIsWide = header.width > header.height
        val uprightIsTall = header.height > header.width
        val resultIsWide = bitmap.width > bitmap.height
        val resultIsTall = bitmap.height > bitmap.width
        val sameShape = (uprightIsWide && resultIsWide) || (uprightIsTall && resultIsTall)
        val turnedShape = (uprightIsWide && resultIsTall) || (uprightIsTall && resultIsWide)
        samsungNote = "exif $orientation, result ${bitmap.width}x${bitmap.height} ${bitmap.config}"
        val degrees =
            when (orientation) {
                // No turn in the file: the result is upright.
                0, 1 -> if (sameShape || !turnedShape) 0 else -1
                // A quarter turn: the shape tells if the decoder applied it.
                6 -> if (sameShape) 0 else if (turnedShape) 90 else -1
                8 -> if (sameShape) 0 else if (turnedShape) 270 else -1
                // A half turn or a mirror: the shape cannot tell.
                else -> -1
            }
        if (degrees < 0) {
            bitmap.recycle()
            return null
        }
        if (degrees == 0) return bitmap
        val matrix = Matrix()
        matrix.postRotate(degrees.toFloat())
        val turned = Bitmap.createBitmap(bitmap, 0, 0, bitmap.width, bitmap.height, matrix, true)
        if (turned !== bitmap) bitmap.recycle()
        samsungNote += ", turned $degrees"
        return turned
    }

    private fun decodeWithAndroid(file: File, sample: Int): Bitmap =
        ImageDecoder.decodeBitmap(ImageDecoder.createSource(file)) { decoder, _, _ ->
            decoder.setTargetSampleSize(sample)
            decoder.setTargetColorSpace(ColorSpace.get(ColorSpace.Named.SRGB))
            decoder.allocator = ImageDecoder.ALLOCATOR_SOFTWARE
            decoder.isMutableRequired = false
        }

    private fun decode(path: String, targetLongSide: Int): Map<String, Any>? {
        val start = SystemClock.elapsedRealtime()
        val file = File(path)
        val header = readHeader(file)
        if (header != null && header.animated) {
            // Flutter must play an animated file itself.
            return null
        }
        val sample =
            if (header == null) 1 else sampleFor(maxOf(header.width, header.height), targetLongSide)
        var decoder = "android"
        var note = ""
        var bitmap: Bitmap? = null
        val samsungMethod =
            when (header?.mimeType) {
                "image/heif" -> samsungHeifDecodeFile
                "image/jpeg" -> samsungJpegDecodeFile
                else -> null
            }
        if (header != null && samsungMethod != null) {
            samsungNote = ""
            bitmap = decodeWithSamsung(samsungMethod, path, header, sample)
            note = samsungNote
            if (bitmap != null) decoder = "samsung"
        }
        if (bitmap == null) bitmap = decodeWithAndroid(file, sample)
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
                "mimeType" to (header?.mimeType ?: ""),
                "decoder" to decoder,
                "note" to note,
                "decodeMs" to (SystemClock.elapsedRealtime() - start).toInt(),
                "bytes" to bytes,
            )
        pixels.recycle()
        return reply
    }

    // One decode at a time uses this note (ThreadLocal keeps the threads apart).
    private val samsungNoteLocal = ThreadLocal<String>()
    private var samsungNote: String
        get() = samsungNoteLocal.get() ?: ""
        set(value) = samsungNoteLocal.set(value)

    private fun samsungMethod(className: String): Method? =
        try {
            Class.forName(className)
                .getMethod("decodeFile", String::class.java, BitmapFactory.Options::class.java)
        } catch (e: Throwable) {
            Log.w("ScreenImageDecoder", "$className not available: $e")
            null
        }

    // Measured on the target phone: 12 MP HEIC at sample 2 in 107 ms (median),
    // against about 200 ms with the Android decoder.
    private val samsungHeifDecodeFile: Method? by lazy {
        samsungMethod("com.samsung.android.media.SemHEIFCodec")
    }

    // The JPEG decoder that Samsung Gallery uses (Quram codec).
    private val samsungJpegDecodeFile: Method? by lazy {
        samsungMethod("com.samsung.android.media.SemBitmapFactory")
    }

    companion object {
        fun register(messenger: BinaryMessenger) {
            MethodChannel(messenger, "io.ente.photos/screen_image_decoder")
                .setMethodCallHandler(ScreenImageDecoder())
        }
    }
}
