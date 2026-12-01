package io.github.ccch1mneyyy.dsh_app.runtime

/** Persistence seam for the next scheduled wake timestamp (backed by SharedPreferences on Android). */
internal interface ScheduleAlarmStore {
    fun readNextWakeAtMs(): Long?
    fun writeNextWakeAtMs(epochMs: Long?)
}

/** AlarmManager seam so JVM tests verify exact/inexact registration and cancellation without Robolectric. */
internal interface ScheduleAlarmBackend {
    fun canScheduleExact(): Boolean
    fun setExactAllowWhileIdle(triggerAtMs: Long)
    fun setInexactAllowWhileIdle(triggerAtMs: Long)
    fun cancel()
}

internal data class ScheduleAlarmSyncResult(
    val armed: Boolean,
    val triggerAtMs: Long?,
    val exact: Boolean,
)

/**
 * Coordinates the single AlarmManager wake-up slot with persisted [nextWakeAtMs].
 *
 * Always persists the latest [nextWakeAtMs] so reboot/time-change broadcasts can re-arm it,
 * registers at most one alarm when idle in [BackgroundWakeMode.SMART], and cancels whenever
 * busy, in [BackgroundWakeMode.ALWAYS_ON], or when no active schedule exists.
 */
internal class ScheduleAlarmCoordinator(
    private val store: ScheduleAlarmStore,
    private val backend: ScheduleAlarmBackend,
) {
    fun sync(
        mode: BackgroundWakeMode,
        holdingWakeLock: Boolean,
        nextWakeAtMs: Long?,
        nowMs: Long,
    ): ScheduleAlarmSyncResult {
        store.writeNextWakeAtMs(nextWakeAtMs)
        if (!RuntimeWakePolicy.shouldArmAlarm(mode, holdingWakeLock, nextWakeAtMs)) {
            backend.cancel()
            return ScheduleAlarmSyncResult(armed = false, triggerAtMs = null, exact = false)
        }
        return arm(nextWakeAtMs!!, nowMs)
    }

    /** Re-arms or cancels from persisted state after reboot, app upgrade, clock/timezone, or permission changes. */
    fun rearmPersisted(mode: BackgroundWakeMode, nowMs: Long): ScheduleAlarmSyncResult {
        val persisted = store.readNextWakeAtMs()
        if (mode != BackgroundWakeMode.SMART || persisted == null) {
            backend.cancel()
            return ScheduleAlarmSyncResult(armed = false, triggerAtMs = null, exact = false)
        }
        return arm(persisted, nowMs)
    }

    fun cancelOnly() {
        backend.cancel()
    }

    /** Clears persisted wake state and cancels any registered alarm (used on explicit stop / failed cold-start). */
    fun clearAndCancel() {
        store.writeNextWakeAtMs(null)
        backend.cancel()
    }

    private fun arm(nextWakeAtMs: Long, nowMs: Long): ScheduleAlarmSyncResult {
        val triggerAtMs = RuntimeWakePolicy.computeAlarmTriggerAtMs(nextWakeAtMs, nowMs)
        val exact = backend.canScheduleExact()
        if (exact) backend.setExactAllowWhileIdle(triggerAtMs)
        else backend.setInexactAllowWhileIdle(triggerAtMs)
        return ScheduleAlarmSyncResult(armed = true, triggerAtMs = triggerAtMs, exact = exact)
    }
}
