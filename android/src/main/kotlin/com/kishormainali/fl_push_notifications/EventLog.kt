package com.kishormainali.fl_push_notifications

/**
 * A bounded log of diagnostics events, so events raised in the background
 * isolate or in native code reach the main isolate later. Each event is one
 * line, `type TAB messageId TAB detail TAB millis`, where an absent field is
 * empty and a present one starts with `~`; tabs, line breaks and backslashes
 * inside values are escaped. One process-wide lock.
 */
class EventLog(private val store: KeyValueStore, private val capacity: Int = DEFAULT_CAPACITY) {
    fun add(event: PushEventMsg) = synchronized(LOCK) {
        val lines = load().toMutableList()
        lines.add(encode(event))
        while (lines.size > capacity) lines.removeAt(0)
        store.putAll(mapOf(KEY to lines.joinToString("\n")))
    }

    /** Returns every logged event, oldest first, and empties the log. */
    fun take(): List<PushEventMsg> = synchronized(LOCK) {
        val lines = load()
        if (lines.isNotEmpty()) store.putAll(mapOf(KEY to null))
        lines.mapNotNull(::decode)
    }

    private fun load(): List<String> =
        (store.getString(KEY) ?: "").split('\n').filter { it.isNotEmpty() }

    private fun encode(e: PushEventMsg) =
        listOf(esc(e.type), opt(e.messageId), opt(e.detail), e.atMillis.toString()).joinToString("\t")

    private fun decode(line: String): PushEventMsg? {
        val f = line.split('\t')
        if (f.size != 4) return null
        return PushEventMsg(
            type = unesc(f[0]),
            messageId = unopt(f[1]),
            detail = unopt(f[2]),
            atMillis = f[3].toLongOrNull() ?: return null,
        )
    }

    private fun opt(s: String?) = if (s == null) "" else "~" + esc(s)
    private fun unopt(s: String) = if (s.startsWith("~")) unesc(s.substring(1)) else null

    private fun esc(s: String) =
        s.replace("\\", "\\\\").replace("\t", "\\t").replace("\n", "\\n").replace("\r", "\\r")

    private fun unesc(s: String): String {
        val sb = StringBuilder(s.length)
        var i = 0
        while (i < s.length) {
            val c = s[i]
            if (c == '\\' && i + 1 < s.length) {
                sb.append(
                    when (val n = s[i + 1]) {
                        't' -> '\t'
                        'n' -> '\n'
                        'r' -> '\r'
                        else -> n
                    },
                )
                i += 2
            } else {
                sb.append(c)
                i++
            }
        }
        return sb.toString()
    }

    companion object {
        const val KEY = "push_notifications.events"
        const val DEFAULT_CAPACITY = 200
        private val LOCK = Any()
    }
}
