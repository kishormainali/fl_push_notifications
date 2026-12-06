package com.kishormainali.fl_push_notifications

import kotlin.test.Test
import kotlin.test.assertEquals
import kotlin.test.assertNull
import kotlin.test.assertTrue

class EventLogTest {
    private val store = InMemoryStore()

    @Test
    fun `events round trip in order and take empties the log`() {
        val log = EventLog(store)
        log.add(PushEventMsg("received", "m1", null, 10))
        log.add(PushEventMsg("displayed", "m1", "ok", 20))
        val out = EventLog(store).take()
        assertEquals(listOf("received", "displayed"), out.map { it.type })
        assertNull(out[0].detail)
        assertEquals("ok", out[1].detail)
        assertEquals(20L, out[1].atMillis)
        assertTrue(log.take().isEmpty())
    }

    @Test
    fun `absent and empty fields stay distinct and separators survive`() {
        val log = EventLog(store)
        log.add(PushEventMsg("t", null, "", 1))
        log.add(PushEventMsg("t", "a\tb\nc\\d", "x\r\ny", 2))
        val (a, b) = log.take()
        assertNull(a.messageId)
        assertEquals("", a.detail)
        assertEquals("a\tb\nc\\d", b.messageId)
        assertEquals("x\r\ny", b.detail)
    }

    @Test
    fun `the oldest events are dropped past capacity`() {
        val log = EventLog(store, capacity = 2)
        listOf("a", "b", "c").forEachIndexed { i, t -> log.add(PushEventMsg(t, null, null, i.toLong())) }
        assertEquals(listOf("b", "c"), log.take().map { it.type })
    }

    @Test
    fun `corrupt lines are skipped`() {
        store.putAll(mapOf(EventLog.KEY to "junk\nonly\ttwo\nok\t\t\t5"))
        assertEquals(listOf("ok"), EventLog(store).take().map { it.type })
    }
}
