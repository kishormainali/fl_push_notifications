package com.kishormainali.fl_push_notifications

/**
 * Dismissals (tap payloads) that happened while no Flutter engine was
 * listening, kept for the next `init`. Bounded: the oldest are dropped past
 * [capacity]. A payload is one line (the JSON escapes line breaks), so lines
 * separate entries. One process-wide lock: the receiver and the plugin each
 * own a queue over the same preferences file.
 */
class DismissQueue(private val store: KeyValueStore, private val capacity: Int = DEFAULT_CAPACITY) {
    fun add(payload: String) = synchronized(LOCK) {
        val entries = load()
        entries.add(payload.replace('\n', ' ').replace('\r', ' '))
        while (entries.size > capacity) entries.removeAt(0)
        store.putAll(mapOf(KEY to entries.joinToString("\n")))
    }

    /** Returns every queued payload, oldest first, and empties the queue. */
    fun take(): List<String> = synchronized(LOCK) {
        val entries = load()
        if (entries.isNotEmpty()) store.putAll(mapOf(KEY to null))
        entries
    }

    private fun load(): MutableList<String> =
        (store.getString(KEY) ?: "").split('\n').filter { it.isNotEmpty() }.toMutableList()

    companion object {
        const val KEY = "push_notifications.pendingDismissals"
        const val DEFAULT_CAPACITY = 50
        private val LOCK = Any()
    }
}
