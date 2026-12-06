package com.kishormainali.fl_push_notifications

import android.app.Notification
import android.app.NotificationManager
import android.content.Context
import android.content.Intent
import android.net.Uri
import android.os.Build
import android.provider.Settings
import android.util.Log

/** A notification this app currently shows, reduced to what cancelling needs. */
data class ActiveEntry(val id: Int, val group: String?, val isSummary: Boolean, val payload: String?)

/** Seam over the system's active notifications so the rules are JVM-testable. */
interface ActiveNotifications {
    fun list(): List<ActiveEntry>
    fun cancel(id: Int)
    fun cancelAll()
}

/** Cancel and inspect rules; the group summary goes with the last child. */
class NotificationCanceller(private val active: ActiveNotifications) {
    fun cancel(id: Int) {
        val group = active.list().firstOrNull { it.id == id }?.group
        active.cancel(id)
        if (group != null) dropOrphanSummary(group)
    }

    fun cancelGroup(key: String) {
        active.list().filter { it.group == key }.forEach { active.cancel(it.id) }
    }

    fun cancelAll() = active.cancelAll()

    /** Tap payloads of the notifications the plugin posted (summaries have none). */
    fun payloads(): List<String> = active.list().mapNotNull { if (it.isSummary) null else it.payload }

    private fun dropOrphanSummary(group: String) {
        val rest = active.list().filter { it.group == group }
        if (rest.isNotEmpty() && rest.all { it.isSummary }) rest.forEach { active.cancel(it.id) }
    }
}

class SystemActiveNotifications(context: Context) : ActiveNotifications {
    private val nm = context.getSystemService(Context.NOTIFICATION_SERVICE) as NotificationManager

    override fun list(): List<ActiveEntry> = nm.activeNotifications.map { sbn ->
        val n = sbn.notification
        ActiveEntry(
            id = sbn.id,
            group = n.group,
            isSummary = n.flags and Notification.FLAG_GROUP_SUMMARY != 0,
            payload = n.extras?.getString(NotificationBuilder.PAYLOAD_EXTRA),
        )
    }

    override fun cancel(id: Int) = nm.cancel(id)
    override fun cancelAll() = nm.cancelAll()
}

/** System notification settings and the "notifications allowed" switch. */
interface NotificationSystem {
    fun enabled(): Boolean
    fun openSettings(channelId: String?)
}

class AndroidNotificationSystem(private val context: Context) : NotificationSystem {
    private val nm = context.getSystemService(Context.NOTIFICATION_SERVICE) as NotificationManager

    override fun enabled(): Boolean = nm.areNotificationsEnabled()

    override fun openSettings(channelId: String?) {
        val intent = if (Build.VERSION.SDK_INT >= Build.VERSION_CODES.O) {
            if (channelId != null && nm.getNotificationChannel(channelId) != null) {
                Intent(Settings.ACTION_CHANNEL_NOTIFICATION_SETTINGS)
                    .putExtra(Settings.EXTRA_CHANNEL_ID, channelId)
            } else {
                Intent(Settings.ACTION_APP_NOTIFICATION_SETTINGS)
            }.putExtra(Settings.EXTRA_APP_PACKAGE, context.packageName)
        } else {
            detailsIntent()
        }
        try {
            context.startActivity(intent.addFlags(Intent.FLAG_ACTIVITY_NEW_TASK))
        } catch (e: Exception) {
            Log.w("fl_push_notifications", "notification settings not available, opening app details: $e")
            context.startActivity(detailsIntent().addFlags(Intent.FLAG_ACTIVITY_NEW_TASK))
        }
    }

    private fun detailsIntent() = Intent(
        Settings.ACTION_APPLICATION_DETAILS_SETTINGS,
        Uri.fromParts("package", context.packageName, null),
    )
}
