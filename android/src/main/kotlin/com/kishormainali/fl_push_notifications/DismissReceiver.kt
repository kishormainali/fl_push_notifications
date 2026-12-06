package com.kishormainali.fl_push_notifications

import android.content.BroadcastReceiver
import android.content.Context
import android.content.Intent

/** Receives the delete intent of a notification posted by this plugin. */
class DismissReceiver : BroadcastReceiver() {
    override fun onReceive(context: Context, intent: Intent) {
        val payload = intent.getStringExtra(NotificationBuilder.PAYLOAD_EXTRA) ?: return
        // No running engine: keep it for the next init instead of dropping it.
        if (!DismissBus.emit(payload)) {
            DismissQueue(SharedPreferencesStore(context)).add(payload)
        }
    }
}

/**
 * Hands dismissals to the running Flutter engine. [emit] returns false when
 * there is no listener (the app process is not running Dart).
 */
object DismissBus {
    @Volatile
    var listener: ((String) -> Unit)? = null

    fun emit(payload: String): Boolean {
        val l = listener ?: return false
        l(payload)
        return true
    }
}
