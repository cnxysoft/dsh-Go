package io.github.ccch1mneyyy.dsh_app.runtime

import org.junit.Assert.assertEquals
import org.junit.Assert.assertFalse
import org.junit.Assert.assertNull
import org.junit.Assert.assertTrue
import org.junit.Test

class ScheduleAlarmCoordinatorTest {
    private class FakeStore(var value: Long? = null) : ScheduleAlarmStore {
        override fun readNextWakeAtMs(): Long? = value
        override fun writeNextWakeAtMs(epochMs: Long?) {
            value = epochMs
        }
    }

    private class FakeBackend(var exactGranted: Boolean = true) : ScheduleAlarmBackend {
        val calls = mutableListOf<String>()
        var activeTriggerAtMs: Long? = null
        var activeExact: Boolean? = null

        override fun canScheduleExact(): Boolean = exactGranted

        override fun setExactAllowWhileIdle(triggerAtMs: Long) {
            calls.add("exact:$triggerAtMs")
            activeTriggerAtMs = triggerAtMs
            activeExact = true
        }

        override fun setInexactAllowWhileIdle(triggerAtMs: Long) {
            calls.add("inexact:$triggerAtMs")
            activeTriggerAtMs = triggerAtMs
            activeExact = false
        }

        override fun cancel() {
            calls.add("cancel")
            activeTriggerAtMs = null
            activeExact = null
        }
    }

    @Test
    fun `registers one exact alarm when idle in smart mode and cancels while busy`() {
        val store = FakeStore()
        val backend = FakeBackend(exactGranted = true)
        val coordinator = ScheduleAlarmCoordinator(store, backend)
        val now = 1_000_000L
        val next = now + 180_000L

        val busyRes = coordinator.sync(BackgroundWakeMode.SMART, holdingWakeLock = true, nextWakeAtMs = next, nowMs = now)
        assertFalse(busyRes.armed)
        assertNull(backend.activeTriggerAtMs)
        assertEquals(next, store.value) // persisted even while busy for reboot recovery

        val idleRes = coordinator.sync(BackgroundWakeMode.SMART, holdingWakeLock = false, nextWakeAtMs = next, nowMs = now)
        assertTrue(idleRes.armed)
        assertTrue(idleRes.exact)
        assertEquals(next, idleRes.triggerAtMs)
        assertEquals(next, backend.activeTriggerAtMs)
        assertEquals(true, backend.activeExact)
    }

    @Test
    fun `falls back to inexact allow-while-idle when exact alarm permission is denied`() {
        val store = FakeStore()
        val backend = FakeBackend(exactGranted = false)
        val coordinator = ScheduleAlarmCoordinator(store, backend)
        val now = 1_000_000L
        val next = now + 300_000L

        val res = coordinator.sync(BackgroundWakeMode.SMART, holdingWakeLock = false, nextWakeAtMs = next, nowMs = now)
        assertTrue(res.armed)
        assertFalse(res.exact)
        assertEquals(next, backend.activeTriggerAtMs)
        assertEquals(false, backend.activeExact)
        assertEquals(listOf("inexact:$next"), backend.calls)
    }

    @Test
    fun `cancels alarm and clears store when all schedules are deleted or mode switches to always-on`() {
        val store = FakeStore()
        val backend = FakeBackend(exactGranted = true)
        val coordinator = ScheduleAlarmCoordinator(store, backend)
        val now = 1_000_000L
        val next = now + 180_000L

        coordinator.sync(BackgroundWakeMode.SMART, holdingWakeLock = false, nextWakeAtMs = next, nowMs = now)
        assertEquals(next, backend.activeTriggerAtMs)

        val deleted = coordinator.sync(BackgroundWakeMode.SMART, holdingWakeLock = false, nextWakeAtMs = null, nowMs = now)
        assertFalse(deleted.armed)
        assertNull(backend.activeTriggerAtMs)
        assertNull(store.value)

        coordinator.sync(BackgroundWakeMode.SMART, holdingWakeLock = false, nextWakeAtMs = next, nowMs = now)
        val alwaysOn = coordinator.sync(BackgroundWakeMode.ALWAYS_ON, holdingWakeLock = true, nextWakeAtMs = next, nowMs = now)
        assertFalse(alwaysOn.armed)
        assertNull(backend.activeTriggerAtMs)
    }

    @Test
    fun `rearms persisted alarm after reboot or clock change and clamps past-due timestamps`() {
        val now = 5_000_000L
        val store = FakeStore(value = now - 30_000L)
        val backend = FakeBackend(exactGranted = true)
        val coordinator = ScheduleAlarmCoordinator(store, backend)

        val rearmed = coordinator.rearmPersisted(BackgroundWakeMode.SMART, nowMs = now)
        assertTrue(rearmed.armed)
        assertTrue(rearmed.exact)
        assertEquals(now + RuntimeWakePolicy.PAST_ALARM_DELAY_MS, rearmed.triggerAtMs)
        assertEquals(now + RuntimeWakePolicy.PAST_ALARM_DELAY_MS, backend.activeTriggerAtMs)

        val suppressed = coordinator.rearmPersisted(BackgroundWakeMode.ALWAYS_ON, nowMs = now)
        assertFalse(suppressed.armed)
        assertNull(backend.activeTriggerAtMs)

        coordinator.sync(BackgroundWakeMode.SMART, holdingWakeLock = false, nextWakeAtMs = now + 60_000L, nowMs = now)
        coordinator.clearAndCancel()
        assertNull(store.value)
        assertNull(backend.activeTriggerAtMs)
        assertFalse(coordinator.rearmPersisted(BackgroundWakeMode.SMART, nowMs = now).armed)
    }
}
