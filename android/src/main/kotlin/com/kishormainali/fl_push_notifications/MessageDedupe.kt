package com.kishormainali.fl_push_notifications

/**
 * Remembers recently handled FCM message ids across process restarts and
 * across the main and background engines, so a redelivered push is handled
 * once. Entries are kept as one `id<TAB>millis` line each, newest last, at
 * most [capacity] of them and none older than [ttlMs].
 *
 * Every call takes one process-wide lock: two engines each own a
 * [MessageDedupe] over the same preferences file.
 */
class MessageDedupe(
    private val store: KeyValueStore,
    private val clock: () -> Long = System::currentTimeMillis,
    private val capacity: Int = DEFAULT_CAPACITY,
    private val ttlMs: Long = DEFAULT_TTL_MS,
) {
    /** True when [id] was not seen yet (it is now recorded), false for a duplicate. */
    fun claim(id: String): Boolean = synchronized(LOCK) {
        val key = clean(id)
        val now = clock()
        val entries = load(now)
        if (entries.any { it.first == key }) return false
        entries.add(key to now)
        while (entries.size > capacity) entries.removeAt(0)
        save(entries)
        true
    }

    /** Forgets [id] so a redelivery can be handled (used when showing it failed). */
    fun release(id: String) = synchronized(LOCK) {
        val key = clean(id)
        val entries = load(clock())
        if (entries.removeAll { it.first == key }) save(entries)
    }

    private fun load(now: Long): MutableList<Pair<String, Long>> {
        val raw = store.getString(KEY) ?: return mutableListOf()
        val out = mutableListOf<Pair<String, Long>>()
        for (line in raw.split('\n')) {
            val tab = line.lastIndexOf('\t')
            if (tab <= 0) continue
            val at = line.substring(tab + 1).toLongOrNull() ?: continue
            if (now - at in 0 until ttlMs) out.add(line.substring(0, tab) to at)
        }
        return out
    }

    private fun save(entries: List<Pair<String, Long>>) =
        store.putAll(mapOf(KEY to entries.joinToString("\n") { "${it.first}\t${it.second}" }))

    /** Separator characters never appear in FCM ids; map them away to be safe. */
    private fun clean(id: String) = id.replace('\n', ' ').replace('\t', ' ')

    companion object {
        const val KEY = "push_notifications.seenMessageIds"
        const val DEFAULT_CAPACITY = 100
        const val DEFAULT_TTL_MS = 24L * 60 * 60 * 1000
        private val LOCK = Any()
    }
}
