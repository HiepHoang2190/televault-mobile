package com.televault.televault

import android.graphics.Bitmap
import android.media.MediaDataSource
import android.media.MediaMetadataRetriever
import android.net.Uri
import android.os.Handler
import android.os.Looper
import io.flutter.embedding.android.FlutterFragmentActivity
import io.flutter.embedding.engine.FlutterEngine
import io.flutter.plugin.common.MethodChannel
import java.io.ByteArrayOutputStream
import java.net.HttpURLConnection
import java.net.URL
import java.util.LinkedHashMap
import java.util.concurrent.Executors
import kotlin.math.max
import kotlin.math.min
import kotlin.math.roundToInt

class MainActivity : FlutterFragmentActivity() {
    private val thumbExecutor = Executors.newSingleThreadExecutor()
    private val mainHandler = Handler(Looper.getMainLooper())

    override fun configureFlutterEngine(flutterEngine: FlutterEngine) {
        super.configureFlutterEngine(flutterEngine)
        TvencPlatform(this, flutterEngine.dartExecutor.binaryMessenger)
        MethodChannel(
            flutterEngine.dartExecutor.binaryMessenger,
            "com.televault.televault/video_thumbnail",
        ).setMethodCallHandler { call, result ->
            when (call.method) {
                "extractThumbnail" -> {
                    val uri = call.argument<String>("uri")
                    val maxSide = (call.argument<Int>("maxSide") ?: 384).coerceIn(64, 1024)
                    if (uri.isNullOrBlank()) {
                        result.success(null)
                        return@setMethodCallHandler
                    }
                    thumbExecutor.execute {
                        val bytes = extractThumbnailBytes(uri, maxSide)
                        mainHandler.post { result.success(bytes) }
                    }
                }
                else -> result.notImplemented()
            }
        }
    }

    override fun onDestroy() {
        thumbExecutor.shutdownNow()
        super.onDestroy()
    }

    private fun extractThumbnailBytes(uriString: String, maxSide: Int): ByteArray? {
        val retriever = MediaMetadataRetriever()
        var dataSource: LoopbackRangeMediaDataSource? = null
        var frame: Bitmap? = null
        var scaled: Bitmap? = null
        return try {
            when {
                uriString.startsWith("file://") -> {
                    val path = Uri.parse(uriString).path ?: return null
                    retriever.setDataSource(path)
                }
                uriString.startsWith("http://127.0.0.1:") ||
                    uriString.startsWith("http://localhost:") -> {
                    dataSource = LoopbackRangeMediaDataSource(uriString)
                    retriever.setDataSource(dataSource)
                }
                else -> {
                    retriever.setDataSource(uriString)
                }
            }

            frame = retriever.getFrameAtTime(
                1_000_000L,
                MediaMetadataRetriever.OPTION_CLOSEST_SYNC,
            ) ?: retriever.getFrameAtTime(
                0L,
                MediaMetadataRetriever.OPTION_CLOSEST_SYNC,
            ) ?: retriever.frameAtTime

            val raw = frame ?: return null
            val largest = max(raw.width, raw.height)
            val target = if (largest > maxSide && largest > 0) {
                val ratio = maxSide.toFloat() / largest.toFloat()
                val w = (raw.width * ratio).roundToInt().coerceAtLeast(1)
                val h = (raw.height * ratio).roundToInt().coerceAtLeast(1)
                Bitmap.createScaledBitmap(raw, w, h, true).also { scaled = it }
            } else {
                raw
            }

            val out = ByteArrayOutputStream()
            val ok = target.compress(Bitmap.CompressFormat.JPEG, 82, out)
            if (!ok) null else out.toByteArray()
        } catch (_: Throwable) {
            null
        } finally {
            try {
                if (scaled != null && scaled !== frame) {
                    scaled?.recycle()
                }
                frame?.recycle()
            } catch (_: Throwable) {
            }
            try {
                retriever.release()
            } catch (_: Throwable) {
            }
            try {
                dataSource?.close()
            } catch (_: Throwable) {
            }
        }
    }
}

/**
 * Streams byte ranges from the app's loopback HTTP `TVENC1` decryption proxy
 * (`127.0.0.1`) directly in-process via [MediaDataSource] so Android's isolated
 * `mediaextractor` process never needs direct socket permissions to `127.0.0.1`,
 * and zero plaintext ever touches disk.
 */
private class LoopbackRangeMediaDataSource(
    private val streamUrl: String,
) : MediaDataSource() {
    companion object {
        private const val BLOCK_SIZE = 256 * 1024
        private const val MAX_BLOCKS = 6
    }

    private val lock = Any()
    private var closed = false
    private var totalSize: Long = -1L

    private val blockCache = object : LinkedHashMap<Long, ByteArray>(MAX_BLOCKS + 1, 0.75f, true) {
        override fun removeEldestEntry(eldest: MutableMap.MutableEntry<Long, ByteArray>?): Boolean {
            if (size > MAX_BLOCKS) {
                eldest?.value?.fill(0)
                return true
            }
            return false
        }
    }

    private fun ensureSizeLoaded(): Long {
        if (totalSize >= 0L) return totalSize
        val conn = (URL(streamUrl).openConnection() as HttpURLConnection).apply {
            requestMethod = "GET"
            connectTimeout = 4000
            readTimeout = 4000
            setRequestProperty("Range", "bytes=0-0")
        }
        try {
            val code = conn.responseCode
            if (code == HttpURLConnection.HTTP_PARTIAL) {
                val contentRange = conn.getHeaderField("Content-Range") ?: ""
                val slash = contentRange.lastIndexOf('/')
                if (slash >= 0 && slash + 1 < contentRange.length) {
                    val parsed = contentRange.substring(slash + 1).trim().toLongOrNull()
                    if (parsed != null && parsed >= 0L) {
                        totalSize = parsed
                        return totalSize
                    }
                }
            }
            if (code in 200..299) {
                val len = conn.contentLengthLong
                if (len >= 0L) {
                    totalSize = len
                    return totalSize
                }
            }
        } finally {
            try {
                conn.inputStream?.close()
            } catch (_: Throwable) {
            }
            conn.disconnect()
        }
        return -1L
    }

    private fun fetchBlock(blockIndex: Long, fileSize: Long): ByteArray? {
        blockCache[blockIndex]?.let { return it }
        val start = blockIndex * BLOCK_SIZE
        if (fileSize >= 0L && start >= fileSize) return ByteArray(0)
        val endInclusive = if (fileSize > 0L) {
            min(start + BLOCK_SIZE - 1L, fileSize - 1L)
        } else {
            start + BLOCK_SIZE - 1L
        }
        val conn = (URL(streamUrl).openConnection() as HttpURLConnection).apply {
            requestMethod = "GET"
            connectTimeout = 4000
            readTimeout = 4000
            setRequestProperty("Range", "bytes=$start-$endInclusive")
        }
        return try {
            val code = conn.responseCode
            if (code != HttpURLConnection.HTTP_PARTIAL && code != HttpURLConnection.HTTP_OK) {
                return null
            }
            val data = conn.inputStream.use { it.readBytes() }
            blockCache[blockIndex] = data
            data
        } catch (_: Throwable) {
            null
        } finally {
            conn.disconnect()
        }
    }

    override fun readAt(position: Long, buffer: ByteArray, offset: Int, size: Int): Int {
        if (size == 0) return 0
        if (position < 0L) return -1
        synchronized(lock) {
            if (closed) return -1
            val fileSize = ensureSizeLoaded()
            if (fileSize >= 0L && position >= fileSize) return -1

            val maxToRead = if (fileSize >= 0L) {
                min(size.toLong(), fileSize - position).toInt()
            } else {
                size
            }

            var copied = 0
            while (copied < maxToRead) {
                val curPos = position + copied
                val blockIdx = curPos / BLOCK_SIZE
                val inBlockOffset = (curPos % BLOCK_SIZE).toInt()
                val block = fetchBlock(blockIdx, fileSize) ?: break
                if (inBlockOffset >= block.size) break
                val chunk = min(maxToRead - copied, block.size - inBlockOffset)
                System.arraycopy(block, inBlockOffset, buffer, offset + copied, chunk)
                copied += chunk
                if (block.size < BLOCK_SIZE) break
            }
            return if (copied == 0) -1 else copied
        }
    }

    override fun getSize(): Long {
        synchronized(lock) {
            if (closed) return -1L
            return ensureSizeLoaded()
        }
    }

    override fun close() {
        synchronized(lock) {
            closed = true
            for (bytes in blockCache.values) {
                bytes.fill(0)
            }
            blockCache.clear()
        }
    }
}
