package io.ente.photos

import android.content.ContentUris
import android.content.Context
import android.graphics.Bitmap
import android.graphics.BitmapFactory
import android.os.Build
import android.os.Handler
import android.os.Looper
import android.os.Process
import android.os.SystemClock
import android.provider.MediaStore
import android.util.Log
import android.util.Size
import io.flutter.plugin.common.BinaryMessenger
import io.flutter.plugin.common.MethodCall
import io.flutter.plugin.common.MethodChannel
import java.io.File
import java.io.FileOutputStream
import java.nio.ByteBuffer
import java.util.concurrent.Executors
import java.util.concurrent.atomic.AtomicInteger

/**
 * Offline fork: thumbnails for the grid, in the manner of Samsung Gallery.
 *
 * Each thumbnail is made one time and kept as a small file in the cache
 * folder of the app. A later request reads that file (a few milliseconds) and
 * gives the raw pixels to Flutter, so Flutter does no decode of its own.
 *
 * The short side of a thumbnail is the requested size, the shape of the
 * picture stays. The name of a cache file has the MediaStore ID, the
 * modification time and the size, so a changed file gets a new thumbnail.
 */
class NativeThumbnailer(private val context: Context) : MethodChannel.MethodCallHandler {
    private val executor = Executors.newFixedThreadPool(6)
    private val warmExecutor =
        Executors.newSingleThreadExecutor { runnable ->
            Thread {
                Process.setThreadPriority(Process.THREAD_PRIORITY_BACKGROUND)
                runnable.run()
            }
        }
    private val main = Handler(Looper.getMainLooper())
    private val cacheDir = File(context.cacheDir, "native_thumbnails")
    private val warmRun = AtomicInteger(0)

    override fun onMethodCall(call: MethodCall, result: MethodChannel.Result) {
        when (call.method) {
            "thumbnail" -> {
                val id = call.argument<String>("id")?.toLongOrNull()
                val video = call.argument<Boolean>("video") ?: false
                val size = call.argument<Int>("size") ?: 256
                val version = call.argument<Number>("version")?.toLong() ?: 0L
                if (id == null) {
                    result.error("argument", "id is missing or not a number", null)
                    return
                }
                executor.execute {
                    try {
                        val reply = thumbnail(id, video, size, version)
                        main.post { result.success(reply) }
                    } catch (e: Throwable) {
                        main.post { result.error("thumbnail", e.toString(), null) }
                    }
                }
            }
            "warm" -> {
                val items = call.argument<List<Map<String, Any?>>>("items") ?: emptyList()
                val size = call.argument<Int>("size") ?: 256
                val run = warmRun.incrementAndGet()
                warmExecutor.execute { warm(items, size, run) }
                result.success(null)
            }
            else -> result.notImplemented()
        }
    }

    private fun cacheFile(id: Long, video: Boolean, size: Int, version: Long) =
        File(cacheDir, "${prefix(id, video, version)}$size")

    private fun prefix(id: Long, video: Boolean, version: Long) =
        "${if (video) "v" else "i"}_${id}_${version}_"

    private fun thumbnail(id: Long, video: Boolean, size: Int, version: Long): Map<String, Any> {
        val start = SystemClock.elapsedRealtime()
        val file = cacheFile(id, video, size, version)
        var source = "cache"
        var bitmap: Bitmap? = null
        if (file.exists()) {
            val options = BitmapFactory.Options()
            options.inPreferredConfig = Bitmap.Config.ARGB_8888
            bitmap = BitmapFactory.decodeFile(file.path, options)
        }
        var made = false
        if (bitmap == null) {
            val result = make(id, video, size)
            bitmap = result.first
            source = result.second
            made = true
        }
        if (bitmap.config != Bitmap.Config.ARGB_8888) {
            val copy = bitmap.copy(Bitmap.Config.ARGB_8888, false)
            bitmap.recycle()
            bitmap = copy
        }
        val bytes = ByteArray(bitmap!!.byteCount)
        bitmap.copyPixelsToBuffer(ByteBuffer.wrap(bytes))
        val reply =
            mapOf(
                "width" to bitmap.width,
                "height" to bitmap.height,
                "rowBytes" to bitmap.rowBytes,
                "source" to source,
                "ms" to (SystemClock.elapsedRealtime() - start).toInt(),
                "bytes" to bytes,
            )
        if (made) {
            // The reply does not wait for the write.
            val toSave = bitmap
            executor.execute {
                save(toSave, file)
                toSave.recycle()
            }
        } else {
            bitmap.recycle()
        }
        return reply
    }

    /** Makes the thumbnail from the media file. The second value names the decoder. */
    private fun make(id: Long, video: Boolean, size: Int): Pair<Bitmap, String> {
        var bitmap: Bitmap? = null
        var source = "system"
        if (!video) {
            val path = imagePath(id)
            if (path != null) {
                try {
                    val decoded =
                        ImageFileDecoder.decode(path, allowAnimated = true) { header ->
                            ImageFileDecoder.sampleFor(minOf(header.width, header.height), size)
                        }
                    if (decoded != null) {
                        bitmap = decoded.bitmap
                        source = decoded.decoder
                    }
                } catch (e: Throwable) {
                    // The system thumbnail is the fallback.
                }
            }
        }
        if (bitmap == null) bitmap = systemThumbnail(id, video, size)
        return Pair(scaleToShortSide(bitmap, size), source)
    }

    private fun imagePath(id: Long): String? {
        val uri = ContentUris.withAppendedId(MediaStore.Files.getContentUri("external"), id)
        return try {
            context.contentResolver
                .query(uri, arrayOf(MediaStore.MediaColumns.DATA), null, null, null)
                ?.use { cursor -> if (cursor.moveToFirst()) cursor.getString(0) else null }
        } catch (e: Throwable) {
            null
        }
    }

    /** The thumbnail of the Android media provider. It also reads a video. */
    private fun systemThumbnail(id: Long, video: Boolean, size: Int): Bitmap {
        if (Build.VERSION.SDK_INT < Build.VERSION_CODES.Q) {
            throw UnsupportedOperationException("No system thumbnail before Android 10")
        }
        val base =
            if (video) {
                MediaStore.Video.Media.EXTERNAL_CONTENT_URI
            } else {
                MediaStore.Images.Media.EXTERNAL_CONTENT_URI
            }
        // The provider fits the picture into the box, so the box has two times
        // the size: the short side then stays at or above the size for the
        // usual shapes.
        return context.contentResolver.loadThumbnail(
            ContentUris.withAppendedId(base, id),
            Size(size * 2, size * 2),
            null,
        )
    }

    private fun scaleToShortSide(bitmap: Bitmap, size: Int): Bitmap {
        val shortSide = minOf(bitmap.width, bitmap.height)
        if (shortSide <= size) return bitmap
        val factor = size.toDouble() / shortSide
        val width = maxOf(1, Math.round(bitmap.width * factor).toInt())
        val height = maxOf(1, Math.round(bitmap.height * factor).toInt())
        val scaled = Bitmap.createScaledBitmap(bitmap, width, height, true)
        if (scaled !== bitmap) bitmap.recycle()
        return scaled
    }

    private fun save(bitmap: Bitmap, file: File) {
        try {
            cacheDir.mkdirs()
            val temporary = File(cacheDir, "${file.name}.${Thread.currentThread().id}.tmp")
            // JPEG has no transparency, so a picture with an alpha channel is
            // a WebP file.
            val format =
                when {
                    !bitmap.hasAlpha() -> Bitmap.CompressFormat.JPEG
                    Build.VERSION.SDK_INT >= Build.VERSION_CODES.R ->
                        Bitmap.CompressFormat.WEBP_LOSSY
                    else -> Bitmap.CompressFormat.PNG
                }
            FileOutputStream(temporary).use { bitmap.compress(format, 90, it) }
            if (!temporary.renameTo(file)) temporary.delete()
        } catch (e: Throwable) {
            Log.w(TAG, "Thumbnail not saved: $e")
        }
    }

    /**
     * Makes the missing thumbnails of [items] (maps with id, video, version),
     * then deletes the cache files of media that is not in the list any more.
     * A newer call stops this one.
     */
    private fun warm(items: List<Map<String, Any?>>, size: Int, run: Int) {
        val start = SystemClock.elapsedRealtime()
        var made = 0
        var present = 0
        var failed = 0
        val keep = HashSet<String>(items.size * 2)
        for (item in items) {
            if (warmRun.get() != run) {
                Log.i(TAG, "Warm pass stopped by a newer one")
                return
            }
            val id = (item["id"] as? String)?.toLongOrNull() ?: continue
            val video = item["video"] as? Boolean ?: false
            val version = (item["version"] as? Number)?.toLong() ?: 0L
            keep.add(prefix(id, video, version))
            val file = cacheFile(id, video, size, version)
            if (file.exists()) {
                present++
                continue
            }
            try {
                val bitmap = make(id, video, size).first
                save(bitmap, file)
                bitmap.recycle()
                made++
            } catch (e: Throwable) {
                failed++
            }
        }
        var deleted = 0
        cacheDir.listFiles()?.forEach { file ->
            val name = file.name
            val stale =
                if (name.endsWith(".tmp")) {
                    System.currentTimeMillis() - file.lastModified() > 60_000
                } else {
                    !keep.contains(name.substring(0, name.lastIndexOf('_') + 1))
                }
            if (stale && file.delete()) deleted++
        }
        Log.i(
            TAG,
            "Warm pass, size $size: $made made, $present present, $failed failed, " +
                "$deleted old files deleted, ${SystemClock.elapsedRealtime() - start} ms",
        )
    }

    companion object {
        private const val TAG = "NativeThumbnailer"

        fun register(context: Context, messenger: BinaryMessenger) {
            MethodChannel(messenger, "io.ente.photos/native_thumbnailer")
                .setMethodCallHandler(NativeThumbnailer(context.applicationContext))
        }
    }
}
