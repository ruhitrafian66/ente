package io.ente.photos

import android.graphics.Bitmap
import android.graphics.BitmapFactory
import android.graphics.ColorSpace
import android.graphics.ImageDecoder
import android.graphics.Matrix
import android.media.ExifInterface
import android.util.Log
import java.io.File
import java.lang.reflect.Method

/**
 * Offline fork: decodes an image file to an upright sRGB bitmap at a
 * power-of-two sample size.
 *
 * A HEIF or JPEG file goes to the Samsung system decoder first (the technique
 * of Samsung Gallery), then to the Android decoder.
 */
object ImageFileDecoder {
    /** Size (upright), type and animation flag of a file. */
    class Header(val width: Int, val height: Int, val mimeType: String, val animated: Boolean)

    class Decoded(
        val bitmap: Bitmap,
        val header: Header?,
        val sample: Int,
        /** "samsung" or "android". */
        val decoder: String,
        val note: String,
    )

    private class HeaderOnly(val header: Header) : RuntimeException()

    /** Reads the header with the Android decoder, with no pixel decode. */
    fun readHeader(file: File): Header? =
        try {
            ImageDecoder.decodeBitmap(ImageDecoder.createSource(file)) { _, info, _ ->
                throw HeaderOnly(
                    Header(info.size.width, info.size.height, info.mimeType, info.isAnimated),
                )
            }
            null
        } catch (e: HeaderOnly) {
            e.header
        } catch (e: Throwable) {
            null
        }

    /** The largest power of two that keeps [side] at or above [target]. */
    fun sampleFor(side: Int, target: Int): Int {
        var sample = 1
        while (side / (sample * 2) >= target) {
            sample *= 2
        }
        return sample
    }

    /**
     * Decodes [path]. [chooseSample] gets the header and returns the sample
     * size. Null for an animated file when [allowAnimated] is false (Flutter
     * must play it); with true the result is the first frame.
     */
    fun decode(path: String, allowAnimated: Boolean, chooseSample: (Header) -> Int): Decoded? {
        val file = File(path)
        val header = readHeader(file)
        if (header != null && header.animated && !allowAnimated) {
            return null
        }
        val sample = if (header == null) 1 else chooseSample(header)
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
            val result = decodeWithSamsung(samsungMethod, path, header, sample)
            bitmap = result.first
            note = result.second
            if (bitmap != null) decoder = "samsung"
        }
        if (bitmap == null) bitmap = decodeWithAndroid(file, sample)
        if (bitmap.config != Bitmap.Config.ARGB_8888) {
            val copy = bitmap.copy(Bitmap.Config.ARGB_8888, false)
            bitmap.recycle()
            bitmap = copy
        }
        return Decoded(bitmap!!, header, sample, decoder, note)
    }

    /**
     * The decoder of the Samsung system, the one that Samsung Gallery uses.
     * The bitmap is null when the call is refused or the orientation of the
     * result is not certain. The second value is a note for the log.
     */
    private fun decodeWithSamsung(
        method: Method,
        path: String,
        header: Header,
        sample: Int,
    ): Pair<Bitmap?, String> {
        val options = BitmapFactory.Options()
        options.inSampleSize = sample
        options.inPreferredConfig = Bitmap.Config.ARGB_8888
        options.inPreferredColorSpace = ColorSpace.get(ColorSpace.Named.SRGB)
        val bitmap =
            try {
                method.invoke(null, path, options) as Bitmap?
            } catch (e: Throwable) {
                return Pair(null, "call failed: ${e.cause ?: e}")
            } ?: return Pair(null, "no result")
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
        var note = "exif $orientation, result ${bitmap.width}x${bitmap.height} ${bitmap.config}"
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
            return Pair(null, note)
        }
        if (degrees == 0) return Pair(bitmap, note)
        val matrix = Matrix()
        matrix.postRotate(degrees.toFloat())
        val turned = Bitmap.createBitmap(bitmap, 0, 0, bitmap.width, bitmap.height, matrix, true)
        if (turned !== bitmap) bitmap.recycle()
        note += ", turned $degrees"
        return Pair(turned, note)
    }

    private fun decodeWithAndroid(file: File, sample: Int): Bitmap =
        ImageDecoder.decodeBitmap(ImageDecoder.createSource(file)) { decoder, _, _ ->
            decoder.setTargetSampleSize(sample)
            decoder.setTargetColorSpace(ColorSpace.get(ColorSpace.Named.SRGB))
            decoder.allocator = ImageDecoder.ALLOCATOR_SOFTWARE
            decoder.isMutableRequired = false
        }

    private fun samsungMethod(className: String): Method? =
        try {
            Class.forName(className)
                .getMethod("decodeFile", String::class.java, BitmapFactory.Options::class.java)
        } catch (e: Throwable) {
            Log.w("ImageFileDecoder", "$className not available: $e")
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
}
