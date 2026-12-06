package com.kishormainali.fl_push_notifications

import android.app.Notification
import android.util.Log
import kotlinx.coroutines.CancellationException

/**
 * `showNotification` flow: optionally download the image, build, post.
 * [I] is the decoded image type (Bitmap in production). An image failure
 * never blocks the notification; it is shown text-only instead.
 *
 * With `imageFirst` (the default) the text waits for the image. Without it
 * the text is posted at once and the same notification id is then replaced
 * by one with the picture (alerting only once); if the image never arrives
 * the text notification simply stays.
 */
class NotificationPresenter<I : Any>(
    private val config: () -> BackgroundConfigMsg?,
    private val loadImage: suspend (url: String, httpsOnly: Boolean) -> I?,
    /** Builds the notification; `update` is true when it replaces a text-only post of the same id. */
    private val build: (NotificationContent, I?, update: Boolean) -> Notification,
    private val canPost: () -> Boolean,
    private val notifier: (id: Int, notification: Notification) -> Unit,
    /** Builds the group summary for a notification with a group key. */
    private val summary: (NotificationContent) -> Pair<Int, Notification>? = { null },
    /** Diagnostics: `(type, content, detail)`, e.g. `imageFallback`. */
    private val onEvent: (type: String, content: NotificationContent, detail: String?) -> Unit = { _, _, _ -> },
) {
    suspend fun show(content: NotificationContent) {
        if (!canPost()) {
            Log.w(TAG, "notification ${content.id} not shown: POST_NOTIFICATIONS not granted")
            return
        }
        val url = content.imageUrl
        val wantsImage = content.imageStyle == ImageStyle.BIG_PICTURE && !url.isNullOrEmpty()
        if (!wantsImage) return post(content, null, update = false)

        val cfg = config()
        if (cfg?.imageFirst == false) {
            post(content, null, update = false)
            val image = load(url!!, cfg.imageHttpsOnly)
            if (image == null) {
                onEvent("imageFallback", content, "image unavailable")
                return
            }
            try {
                post(content, image, update = true)
            } catch (e: CancellationException) {
                throw e
            } catch (e: Exception) {
                // The text notification is already on screen.
                Log.w(TAG, "adding the image failed, keeping the text notification: $e")
                onEvent("imageFallback", content, "image post failed")
            }
            return
        }

        val image = load(url!!, cfg?.imageHttpsOnly ?: true)
        if (image != null) {
            try {
                post(content, image, update = false)
                return
            } catch (e: CancellationException) {
                throw e
            } catch (e: Exception) {
                // e.g. a bitmap the builder or binder rejects: never lose the
                // notification, retry once without the image.
                Log.w(TAG, "notification with image failed, retrying text-only: $e")
            }
        }
        onEvent("imageFallback", content, if (image == null) "image unavailable" else "image post failed")
        post(content, null, update = false)
    }

    private suspend fun load(url: String, httpsOnly: Boolean): I? = try {
        loadImage(url, httpsOnly)
    } catch (e: CancellationException) {
        throw e
    } catch (e: Exception) {
        Log.w(TAG, "image load failed, showing text-only: $e")
        null
    }

    private fun post(content: NotificationContent, image: I?, update: Boolean) {
        val notification = build(content, image, update)
        try {
            // Same id replaces the existing notification instead of stacking.
            notifier(content.id.toInt(), notification)
            if (!content.groupKey.isNullOrEmpty()) {
                summary(content)?.let { (id, n) -> notifier(id, n) }
            }
        } catch (e: SecurityException) {
            Log.w(TAG, "notify denied: $e")
        }
    }

    private companion object {
        const val TAG = "fl_push_notifications"
    }
}
