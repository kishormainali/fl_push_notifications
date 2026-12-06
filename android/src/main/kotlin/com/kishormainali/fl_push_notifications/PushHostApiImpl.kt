package com.kishormainali.fl_push_notifications

import kotlinx.coroutines.Dispatchers
import kotlinx.coroutines.withContext

/** Native implementation of [PushHostApi]. */
class PushHostApiImpl(
    private val badge: BadgeHandler,
    private val storage: PushStorage,
    private val channels: ChannelManager,
    private val presenter: NotificationPresenter<*>,
    private val downloader: ImageDownloader,
    /** Returns the launch tap and delivers any further queued taps live. */
    private val takeLaunchPayload: () -> String?,
    /** Resolves an app string resource by name; null when missing. */
    private val resolveString: (String, List<String>) -> String? = { _, _ -> null },
    private val canceller: NotificationCanceller? = null,
    private val system: NotificationSystem? = null,
) : PushHostApi {
    override fun isBadgeSupported(): Boolean = badge.isBadgeSupported()
    override fun setBadgeCount(count: Long) = badge.setBadgeCount(count)
    override fun getBadgeCount(): Long? = badge.getBadgeCount()
    override fun clearBadge() = badge.clearBadge()
    override fun incrementBadge(): Long = badge.incrementBadge()
    override fun createChannel(c: ChannelConfig) = channels.create(c)
    override fun deleteChannel(id: String) = channels.delete(id)
    override fun getLastLaunchId(): String? = storage.getLastLaunchId()
    override fun setLastLaunchId(id: String) = storage.setLastLaunchId(id)
    override fun saveBackgroundConfig(config: BackgroundConfigMsg) =
        storage.saveBackgroundConfig(config)
    override fun loadBackgroundConfig(): BackgroundConfigMsg? = storage.loadBackgroundConfig()
    override fun cancelNotification(id: Long) = requireNotNull(canceller).cancel(id.toInt())
    override fun cancelGroup(groupKey: String) = requireNotNull(canceller).cancelGroup(groupKey)
    override fun cancelAll() = requireNotNull(canceller).cancelAll()
    override fun getActivePayloads(): List<String> = requireNotNull(canceller).payloads()
    override fun areNotificationsEnabled(): Boolean = system?.enabled() ?: true
    override fun isChannelBlocked(id: String): Boolean = channels.isBlocked(id)
    override suspend fun openNotificationSettings(channelId: String?) =
        requireNotNull(system).openSettings(channelId)
    override fun recordEvents(events: List<PushEventMsg>) = events.forEach(storage.events::add)
    override fun takeEvents(): List<PushEventMsg> = storage.events.take()
    override fun takePendingDismissals(): List<String> = storage.dismissals.take()
    override fun claimMessageId(id: String): Boolean = storage.messageIds.claim(id)
    override fun releaseMessageId(id: String) = storage.messageIds.release(id)
    override fun consumeLaunchPayload(): String? = takeLaunchPayload()
    override fun resolveLocalizedString(key: String, args: List<String>): String? =
        resolveString(key, args)
    override suspend fun showNotification(content: NotificationContent) = presenter.show(content)
    override suspend fun downloadImage(
        url: String,
        timeoutMs: Long,
        maxBytes: Long,
        httpsOnly: Boolean,
    ): String? = withContext(Dispatchers.IO) {
        downloader.download(url, timeoutMs, maxBytes, httpsOnly)?.absolutePath
    }
}
