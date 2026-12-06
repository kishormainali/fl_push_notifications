package com.kishormainali.fl_push_notifications

import android.util.Log
import java.io.File
import java.net.HttpURLConnection
import java.net.URI
import java.net.URL

/**
 * Downloads notification images into [cacheDir] (a temp/cache directory).
 * Every failure yields `null` so callers can fall back to a text-only
 * notification.
 *
 * There is no cache: an image is used for one notification, so each download
 * gets its own file and the caller deletes it once the image is decoded.
 * Files that outlive a crash are swept ([staleAfterMs] after their last
 * write) at the start of the next download.
 */
class ImageDownloader(
    private val cacheDir: File,
    private val staleAfterMs: Long = STALE_AFTER_MS,
) {

    fun download(url: String, timeoutMs: Long, maxBytes: Long, httpsOnly: Boolean): File? =
        download(url, timeoutMs, maxBytes, schemePolicy(httpsOnly))

    /** [isAllowed] is applied to the initial URL and to every redirect target. */
    internal fun download(
        url: String,
        timeoutMs: Long,
        maxBytes: Long,
        isAllowed: (URL) -> Boolean,
    ): File? {
        val part = arrayOfNulls<File>(1)
        return try {
            fetch(url, timeoutMs, maxBytes, isAllowed, part)
        } catch (e: Exception) {
            fail("download failed: ${e.javaClass.simpleName}")
        } finally {
            part[0]?.delete()
        }
    }

    /** Partial downloads are tracked in [part] so the caller can delete them. */
    private fun fetch(
        url: String,
        timeoutMs: Long,
        maxBytes: Long,
        isAllowed: (URL) -> Boolean,
        part: Array<File?>,
    ): File? {
        var current = parse(url) ?: return fail("malformed url")
        if (!isAllowed(current)) return fail("url not allowed")
        sweepStale()

        // One budget for the whole download, redirects included: every hop
        // only gets what is left of it.
        val deadline = System.nanoTime() + timeoutMs * 1_000_000
        var redirects = 0
        while (true) {
            val remainingMs = (deadline - System.nanoTime()) / 1_000_000
            if (remainingMs <= 0) return fail("timeout")
            val timeout = remainingMs.coerceAtMost(Int.MAX_VALUE.toLong()).toInt()
            val conn = current.openConnection() as HttpURLConnection
            try {
                conn.instanceFollowRedirects = false
                conn.connectTimeout = timeout
                conn.readTimeout = timeout
                val code = conn.responseCode
                if (code in 300..399) {
                    val location = conn.getHeaderField("Location")
                        ?: return fail("redirect without location")
                    if (++redirects > MAX_REDIRECTS) return fail("too many redirects")
                    current = URL(current, location)
                    if (!isAllowed(current)) return fail("redirect not allowed")
                    continue
                }
                if (code !in 200..299) return fail("http $code")
                if (conn.contentLengthLong > maxBytes) return fail("content-length over cap")

                cacheDir.mkdirs()
                val tmp = File.createTempFile(FILE_PREFIX, ".img", cacheDir)
                part[0] = tmp
                var total = 0L
                conn.inputStream.use { input ->
                    tmp.outputStream().use { out ->
                        val buf = ByteArray(8 * 1024)
                        while (true) {
                            val n = input.read(buf)
                            if (n < 0) break
                            total += n
                            if (total > maxBytes) return fail("body over cap")
                            if (System.nanoTime() > deadline) return fail("timeout")
                            out.write(buf, 0, n)
                        }
                    }
                }
                if (total == 0L) return fail("empty body")
                part[0] = null
                return tmp
            } finally {
                conn.disconnect()
            }
        }
    }

    /** Deletes this downloader's files older than [staleAfterMs] (left by a crash). */
    private fun sweepStale() {
        val cutoff = System.currentTimeMillis() - staleAfterMs
        cacheDir.listFiles()?.forEach { f ->
            if (f.name.startsWith(FILE_PREFIX) && f.lastModified() < cutoff) f.delete()
        }
    }

    private fun fail(reason: String): File? {
        Log.d(TAG, "image download skipped: $reason")
        return null
    }

    companion object {
        private const val TAG = "fl_push_notifications"
        private const val MAX_REDIRECTS = 5
        private const val FILE_PREFIX = "push_notifications_img_"
        const val STALE_AFTER_MS = 60L * 60 * 1000

        /** https always; http only when [httpsOnly] is false; nothing else. */
        fun schemePolicy(httpsOnly: Boolean): (URL) -> Boolean = { u ->
            val scheme = u.protocol.lowercase()
            scheme == "https" || (!httpsOnly && scheme == "http")
        }

        private fun parse(url: String): URL? = try {
            val uri = URI(url)
            if (uri.host.isNullOrEmpty()) null else uri.toURL()
        } catch (e: Exception) {
            null
        }
    }
}
