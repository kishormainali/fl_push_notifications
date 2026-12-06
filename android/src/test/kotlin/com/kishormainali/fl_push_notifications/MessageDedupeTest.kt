package com.kishormainali.fl_push_notifications

import kotlin.test.Test
import kotlin.test.assertEquals
import kotlin.test.assertFalse
import kotlin.test.assertTrue

class MessageDedupeTest {
    private var now = 1_000_000L
    private val store = InMemoryStore()

    private fun dedupe(capacity: Int = 100, ttlMs: Long = 1000, s: KeyValueStore = store) =
        MessageDedupe(s, { now }, capacity, ttlMs)

    @Test
    fun `first claim wins and the same id is a duplicate`() {
        val d = dedupe()
        assertTrue(d.claim("a"))
        assertFalse(d.claim("a"))
        assertTrue(d.claim("b"))
    }

    @Test
    fun `a second instance over the same store sees earlier claims`() {
        assertTrue(dedupe().claim("a"))
        assertFalse(dedupe().claim("a"))
    }

    @Test
    fun `release lets the id be claimed again`() {
        val d = dedupe()
        d.claim("a")
        d.release("a")
        assertTrue(d.claim("a"))
    }

    @Test
    fun `capacity evicts the oldest id`() {
        val d = dedupe(capacity = 2)
        d.claim("a")
        d.claim("b")
        d.claim("c")
        assertTrue(d.claim("a"), "a was evicted")
        assertFalse(d.claim("c"))
    }

    @Test
    fun `ids expire after the ttl`() {
        val d = dedupe(ttlMs = 1000)
        d.claim("a")
        now += 999
        assertFalse(d.claim("a"))
        now += 1000
        assertTrue(d.claim("a"), "expired")
    }

    @Test
    fun `ids with separator characters round trip`() {
        val d = dedupe()
        assertTrue(d.claim("0:1\t2\n3"))
        assertFalse(d.claim("0:1\t2\n3"))
    }

    @Test
    fun `corrupt stored data is ignored`() {
        store.putAll(mapOf(MessageDedupe.KEY to "garbage\n\t5\nx\tnotanumber"))
        assertTrue(dedupe().claim("a"))
    }

    @Test
    fun `concurrent claims of one id have exactly one winner`() {
        val winners = java.util.concurrent.atomic.AtomicInteger()
        // Separate MessageDedupe instances (one per engine) over one shared store.
        val shared = SyncStore()
        val racers = (1..16).map {
            Thread { if (MessageDedupe(shared, { now }).claim("same")) winners.incrementAndGet() }
        }
        racers.forEach { it.start() }
        racers.forEach { it.join() }
        assertEquals(1, winners.get())
    }

    /** Like [InMemoryStore] but safe to touch from several threads. */
    private class SyncStore : KeyValueStore {
        private val map = java.util.concurrent.ConcurrentHashMap<String, Any>()
        override fun getString(key: String) = map[key] as String?
        override fun getLong(key: String) = map[key] as Long?
        override fun getBoolean(key: String) = map[key] as Boolean?
        override fun putAll(values: Map<String, Any?>) {
            for ((k, v) in values) if (v == null) map.remove(k) else map[k] = v
        }
    }
}
