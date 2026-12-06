package com.kishormainali.fl_push_notifications

import kotlin.test.Test
import kotlin.test.assertEquals
import kotlin.test.assertTrue

private class FakeActive(vararg entries: ActiveEntry) : ActiveNotifications {
    val items = entries.toMutableList()
    var clearedAll = false
    override fun list() = items.toList()
    override fun cancel(id: Int) {
        items.removeAll { it.id == id }
    }
    override fun cancelAll() {
        clearedAll = true
        items.clear()
    }
}

class NotificationCancellerTest {
    private fun child(id: Int, group: String? = null, payload: String? = "p$id") =
        ActiveEntry(id, group, isSummary = false, payload = payload)

    private fun summary(id: Int, group: String) = ActiveEntry(id, group, isSummary = true, payload = null)

    @Test
    fun `cancel removes one notification and leaves the others`() {
        val a = FakeActive(child(1), child(2))
        NotificationCanceller(a).cancel(1)
        assertEquals(listOf(2), a.items.map { it.id })
    }

    @Test
    fun `cancelling the last child of a group removes its summary too`() {
        val a = FakeActive(child(1, "g"), child(2, "g"), summary(99, "g"))
        val c = NotificationCanceller(a)
        c.cancel(1)
        assertEquals(setOf(2, 99), a.items.map { it.id }.toSet())
        c.cancel(2)
        assertTrue(a.items.isEmpty())
    }

    @Test
    fun `cancelGroup removes children and summary but not other groups`() {
        val a = FakeActive(child(1, "g"), summary(99, "g"), child(3, "h"), child(4))
        NotificationCanceller(a).cancelGroup("g")
        assertEquals(setOf(3, 4), a.items.map { it.id }.toSet())
    }

    @Test
    fun `cancelAll clears everything`() {
        val a = FakeActive(child(1), summary(9, "g"))
        NotificationCanceller(a).cancelAll()
        assertTrue(a.clearedAll)
    }

    @Test
    fun `payloads skip summaries and notifications without one`() {
        val a = FakeActive(child(1), summary(9, "g"), child(2, payload = null), child(3, "g"))
        assertEquals(listOf("p1", "p3"), NotificationCanceller(a).payloads())
    }

    @Test
    fun `cancelling an unknown id is harmless`() {
        val a = FakeActive(child(1))
        NotificationCanceller(a).cancel(42)
        assertEquals(1, a.items.size)
    }
}
