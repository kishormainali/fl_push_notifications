package com.kishormainali.fl_push_notifications

import kotlin.test.Test
import kotlin.test.assertEquals
import kotlin.test.assertTrue

class DismissQueueTest {
    private val store = InMemoryStore()

    @Test
    fun `take returns payloads oldest first and empties the queue`() {
        val q = DismissQueue(store)
        q.add("a")
        q.add("b")
        assertEquals(listOf("a", "b"), DismissQueue(store).take())
        assertTrue(q.take().isEmpty())
    }

    @Test
    fun `the oldest are dropped past capacity`() {
        val q = DismissQueue(store, capacity = 2)
        listOf("a", "b", "c").forEach(q::add)
        assertEquals(listOf("b", "c"), q.take())
    }

    @Test
    fun `line breaks inside a payload cannot split an entry`() {
        val q = DismissQueue(store)
        q.add("x\ny")
        assertEquals(1, q.take().size)
    }

    @Test
    fun `empty queue yields an empty list`() {
        assertTrue(DismissQueue(store).take().isEmpty())
    }
}
