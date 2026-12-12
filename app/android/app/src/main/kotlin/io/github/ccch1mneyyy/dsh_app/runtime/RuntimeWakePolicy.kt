package io.github.ccch1mneyyy.dsh_app.runtime

/** User-selectable Android WakeLock policy for [DshService]. */
internal enum class BackgroundWakeMode(val wire: String) {
    /** Release the WakeLock when idle so Linux suspend / Android Doze work, waking via AlarmManager for schedules. */
    SMART("smart"),

    /** Hold a bounded, periodically renewed WakeLock continuously while DshService is running. */
    ALWAYS_ON("alwaysOn"),
    ;

    companion object {
        fun parse(wire: String?): BackgroundWakeMode = when (wire) {
            ALWAYS_ON.wire -> ALWAYS_ON
            else -> SMART
        }
    }
}

/** User-selectable foreground window keep-screen-on policy for [MainActivity]. */
internal enum class ForegroundKeepScreenMode(val wire: String) {
    OFF("off"),
    CHARGING("charging"),
    ALWAYS("always"),
    ;

    companion object {
        fun parse(wire: String?): ForegroundKeepScreenMode = when (wire) {
            CHARGING.wire -> CHARGING
            ALWAYS.wire -> ALWAYS
            else -> OFF
        }
    }
}

/** Snapshot of all inputs deciding whether [DshService] should hold a WakeLock right now. */
internal data class WakeSignals(
    val mode: BackgroundWakeMode,
    val installingOrStarting: Boolean,
    val appVisible: Boolean,
    val turnRunning: Boolean,
    val phoneTaskActive: Boolean,
    val engineBusy: Boolean,
    val nowMs: Long,
    val wakeWindowUntilMs: Long,
    val lastBusyAtMs: Long,
)

/**
 * Pure policy for bounded WakeLock renewal, idle release, and AlarmManager wake arming.
 * Kept free of Android framework types so JVM tests cover every branch directly.
 */
internal object RuntimeWakePolicy {
    /** 10-minute safety cap per acquire() so a hung handler never leaks a WakeLock forever. */
    const val WAKELOCK_TIMEOUT_MS = 10 * 60_000L

    /** Renew well before [WAKELOCK_TIMEOUT_MS] expires so a single handler stall cannot drop the lock. */
    const val RENEW_INTERVAL_MS = 90_000L

    /** Keep the CPU awake briefly after work finishes before releasing into Doze. */
    const val IDLE_GRACE_MS = 60_000L

    /** Minimum wake window after an AlarmManager wake so dsh-schedule can drive and start a turn. */
    const val ALARM_WAKE_WINDOW_MS = 45_000L

    /** Delay used when re-arming a persisted alarm whose target timestamp is already in the past (e.g. after reboot). */
    const val PAST_ALARM_DELAY_MS = 5_000L

    /** True when any of the five live work signals currently requires keeping the CPU awake. */
    fun isActivelyBusy(signals: WakeSignals): Boolean =
        signals.installingOrStarting ||
            signals.appVisible ||
            signals.turnRunning ||
            signals.phoneTaskActive ||
            signals.engineBusy ||
            signals.nowMs < signals.wakeWindowUntilMs

    /** True when [DshService] should hold/renew the WakeLock rather than releasing it for Doze. */
    fun shouldHoldWakeLock(signals: WakeSignals): Boolean {
        if (signals.mode == BackgroundWakeMode.ALWAYS_ON) return true
        if (isActivelyBusy(signals)) return true
        return signals.nowMs - signals.lastBusyAtMs < IDLE_GRACE_MS
    }

    /** Delay until the next policy re-evaluation tick while the WakeLock is held. */
    fun nextTickDelayMs(signals: WakeSignals): Long {
        if (signals.mode == BackgroundWakeMode.ALWAYS_ON) return RENEW_INTERVAL_MS
        if (isActivelyBusy(signals)) {
            val windowRemaining = signals.wakeWindowUntilMs - signals.nowMs
            return if (
                !signals.installingOrStarting &&
                !signals.appVisible &&
                !signals.turnRunning &&
                !signals.phoneTaskActive &&
                !signals.engineBusy &&
                windowRemaining in 1 until RENEW_INTERVAL_MS
            ) windowRemaining else RENEW_INTERVAL_MS
        }
        val elapsed = (signals.nowMs - signals.lastBusyAtMs).coerceAtLeast(0L)
        return (IDLE_GRACE_MS - elapsed).coerceIn(0L, RENEW_INTERVAL_MS)
    }

    /** True only when the device is about to sleep in SMART mode and has a future/due schedule to wake for. */
    fun shouldArmAlarm(mode: BackgroundWakeMode, holdingWakeLock: Boolean, nextWakeAtMs: Long?): Boolean =
        mode == BackgroundWakeMode.SMART && !holdingWakeLock && nextWakeAtMs != null

    /** Clamps past-due persisted alarm timestamps to a short post-boot/rearm delay. */
    fun computeAlarmTriggerAtMs(nextWakeAtMs: Long, nowMs: Long): Long =
        if (nextWakeAtMs <= nowMs) nowMs + PAST_ALARM_DELAY_MS else nextWakeAtMs

    /** True when [MainActivity] should hold `WindowManager.LayoutParams.FLAG_KEEP_SCREEN_ON`. */
    fun shouldKeepForegroundScreenOn(
        mode: ForegroundKeepScreenMode,
        onlyWhenRunning: Boolean,
        appVisible: Boolean,
        charging: Boolean,
        taskRunning: Boolean,
    ): Boolean {
        if (!appVisible) return false
        val modeAllowed = when (mode) {
            ForegroundKeepScreenMode.OFF -> false
            ForegroundKeepScreenMode.CHARGING -> charging
            ForegroundKeepScreenMode.ALWAYS -> true
        }
        if (!modeAllowed) return false
        return !onlyWhenRunning || taskRunning
    }

    /** Minimum idle-dim delay (ms) before dimming the foreground window while keeping it awake. */
    const val MIN_IDLE_DIM_DELAY_MS = 15_000L

    /** Maximum idle-dim delay (ms) so long system timeouts still dim promptly for OLED protection once unattended. */
    const val MAX_IDLE_DIM_DELAY_MS = 45_000L

    /** Brief zero-permission sensor window (ms) before dimming to check if the phone is held in hand. */
    const val HANDHELD_PROBE_WINDOW_MS = 1_500L

    /** Minimum throttle interval (ms) for resetting the idle-dim timer on stateless scroll-wheel events. */
    const val SCROLL_WHEEL_RESET_THROTTLE_MS = 1_000L

    /** Computes the idle-dim delay (~3/4 of the system screen-off timeout, clamped to 15–45 s). */
    fun computeIdleDimDelayMs(systemScreenOffTimeoutMs: Long): Long {
        if (systemScreenOffTimeoutMs <= 0L) return MAX_IDLE_DIM_DELAY_MS
        return (systemScreenOffTimeoutMs * 3L / 4L).coerceIn(MIN_IDLE_DIM_DELAY_MS, MAX_IDLE_DIM_DELAY_MS)
    }

    /** True when the foreground window should currently dim to minimum backlight while staying awake. */
    fun shouldDimForegroundScreen(
        keepScreenOn: Boolean,
        dimWhenIdle: Boolean,
        idleElapsedMs: Long,
        dimDelayMs: Long,
    ): Boolean = keepScreenOn && dimWhenIdle && dimDelayMs > 0L && idleElapsedMs >= dimDelayMs
}

/**
 * Pure-Kotlin handheld micro-motion detector used only during the brief [RuntimeWakePolicy.HANDHELD_PROBE_WINDOW_MS]
 * window right before idle-dimming. Requires at least [REQUIRED_HITS] samples above threshold to ignore a single bump.
 */
internal class HandheldMotionDetector(private val isGyroscope: Boolean) {
    private var hits = 0
    private var first: Acceleration? = null
    private var second: Acceleration? = null
    private var rest: Acceleration? = null

    val detected: Boolean get() = hits >= REQUIRED_HITS

    fun onSample(x: Float, y: Float, z: Float): Boolean {
        if (detected) return true
        if (!x.isFinite() || !y.isFinite() || !z.isFinite()) return false
        if (isGyroscope) {
            val mag = kotlin.math.sqrt((x * x + y * y + z * z).toDouble())
            if (mag >= GYRO_RAD_PER_SEC_THRESHOLD) hits++
        } else {
            onAcceleration(Acceleration(x, y, z))
        }
        return detected
    }

    private fun onAcceleration(sample: Acceleration) {
        val base = rest
        val a = first
        val b = second
        // Either of the first two samples can be a bump. A matching pair establishes
        // rest; three distinct samples already show two successive movements.
        when {
            base != null -> hits = if (sample.movedFrom(base)) hits + 1 else 0
            a == null -> first = sample
            !sample.movedFrom(a) -> rest = a
            b == null -> second = sample
            !sample.movedFrom(b) -> rest = b
            else -> hits = REQUIRED_HITS
        }
    }

    private class Acceleration(val x: Float, val y: Float, val z: Float) {
        fun movedFrom(other: Acceleration): Boolean {
            val dx = x - other.x
            val dy = y - other.y
            val dz = z - other.z
            return dx * dx + dy * dy + dz * dz >= ACCEL_DELTA_THRESHOLD * ACCEL_DELTA_THRESHOLD
        }
    }

    companion object {
        const val REQUIRED_HITS = 2
        const val GYRO_RAD_PER_SEC_THRESHOLD = 0.045
        const val ACCEL_DELTA_THRESHOLD = 0.25
    }
}
