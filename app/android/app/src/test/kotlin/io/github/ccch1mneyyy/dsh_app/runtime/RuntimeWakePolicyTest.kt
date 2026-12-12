package io.github.ccch1mneyyy.dsh_app.runtime

import org.junit.Assert.assertEquals
import org.junit.Assert.assertFalse
import org.junit.Assert.assertTrue
import org.junit.Test

class RuntimeWakePolicyTest {
    private fun baseIdle(
        mode: BackgroundWakeMode = BackgroundWakeMode.SMART,
        nowMs: Long = 1_000_000L,
        lastBusyAtMs: Long = 1_000_000L - RuntimeWakePolicy.IDLE_GRACE_MS - 1_000L,
    ) = WakeSignals(
        mode = mode,
        installingOrStarting = false,
        appVisible = false,
        turnRunning = false,
        phoneTaskActive = false,
        engineBusy = false,
        nowMs = nowMs,
        wakeWindowUntilMs = 0L,
        lastBusyAtMs = lastBusyAtMs,
    )

    @Test
    fun `holds wake lock for each of the five active conditions in smart mode`() {
        val idle = baseIdle()
        assertFalse(RuntimeWakePolicy.shouldHoldWakeLock(idle))

        assertTrue(RuntimeWakePolicy.shouldHoldWakeLock(idle.copy(installingOrStarting = true)))
        assertTrue(RuntimeWakePolicy.shouldHoldWakeLock(idle.copy(appVisible = true)))
        assertTrue(RuntimeWakePolicy.shouldHoldWakeLock(idle.copy(turnRunning = true)))
        assertTrue(RuntimeWakePolicy.shouldHoldWakeLock(idle.copy(phoneTaskActive = true)))
        assertTrue(RuntimeWakePolicy.shouldHoldWakeLock(idle.copy(wakeWindowUntilMs = idle.nowMs + 10_000L)))
        assertTrue(RuntimeWakePolicy.shouldHoldWakeLock(idle.copy(engineBusy = true)))
    }

    @Test
    fun `holds wake lock during idle grace window and releases once grace elapses`() {
        val now = 2_000_000L
        val withinGrace = baseIdle(nowMs = now, lastBusyAtMs = now - RuntimeWakePolicy.IDLE_GRACE_MS + 5_000L)
        assertTrue(RuntimeWakePolicy.shouldHoldWakeLock(withinGrace))
        assertEquals(5_000L, RuntimeWakePolicy.nextTickDelayMs(withinGrace))

        val graceExpired = baseIdle(nowMs = now, lastBusyAtMs = now - RuntimeWakePolicy.IDLE_GRACE_MS)
        assertFalse(RuntimeWakePolicy.shouldHoldWakeLock(graceExpired))
    }

    @Test
    fun `always-on mode holds wake lock even when completely idle`() {
        val alwaysIdle = baseIdle(mode = BackgroundWakeMode.ALWAYS_ON)
        assertTrue(RuntimeWakePolicy.shouldHoldWakeLock(alwaysIdle))
        assertEquals(RuntimeWakePolicy.RENEW_INTERVAL_MS, RuntimeWakePolicy.nextTickDelayMs(alwaysIdle))
        assertFalse(RuntimeWakePolicy.shouldArmAlarm(BackgroundWakeMode.ALWAYS_ON, holdingWakeLock = false, nextWakeAtMs = 5_000_000L))
    }

    @Test
    fun `renewal interval leaves generous safety margin under wake lock timeout`() {
        assertTrue(RuntimeWakePolicy.WAKELOCK_TIMEOUT_MS >= 10 * 60_000L)
        assertTrue(RuntimeWakePolicy.RENEW_INTERVAL_MS <= 2 * 60_000L)
        assertTrue(RuntimeWakePolicy.WAKELOCK_TIMEOUT_MS >= RuntimeWakePolicy.RENEW_INTERVAL_MS * 5)
    }

    @Test
    fun `clamps past-due alarm timestamps to short post-rearm delay`() {
        val now = 3_000_000L
        assertEquals(now + RuntimeWakePolicy.PAST_ALARM_DELAY_MS, RuntimeWakePolicy.computeAlarmTriggerAtMs(now - 60_000L, now))
        assertEquals(now + RuntimeWakePolicy.PAST_ALARM_DELAY_MS, RuntimeWakePolicy.computeAlarmTriggerAtMs(now, now))
        assertEquals(now + 180_000L, RuntimeWakePolicy.computeAlarmTriggerAtMs(now + 180_000L, now))
    }

    @Test
    fun `parses wake mode wire strings with smart default`() {
        assertEquals(BackgroundWakeMode.SMART, BackgroundWakeMode.parse(null))
        assertEquals(BackgroundWakeMode.SMART, BackgroundWakeMode.parse("smart"))
        assertEquals(BackgroundWakeMode.SMART, BackgroundWakeMode.parse("unknown"))
        assertEquals(BackgroundWakeMode.ALWAYS_ON, BackgroundWakeMode.parse("alwaysOn"))
    }

    @Test
    fun `parses foreground keep-screen mode with off default`() {
        assertEquals(ForegroundKeepScreenMode.OFF, ForegroundKeepScreenMode.parse(null))
        assertEquals(ForegroundKeepScreenMode.OFF, ForegroundKeepScreenMode.parse("off"))
        assertEquals(ForegroundKeepScreenMode.OFF, ForegroundKeepScreenMode.parse("unknown"))
        assertEquals(ForegroundKeepScreenMode.CHARGING, ForegroundKeepScreenMode.parse("charging"))
        assertEquals(ForegroundKeepScreenMode.ALWAYS, ForegroundKeepScreenMode.parse("always"))
    }

    @Test
    fun `keeps foreground screen on only when visible, mode matches, and task condition passes`() {
        assertFalse(
            RuntimeWakePolicy.shouldKeepForegroundScreenOn(
                mode = ForegroundKeepScreenMode.OFF,
                onlyWhenRunning = false,
                appVisible = true,
                charging = true,
                taskRunning = true,
            ),
        )
        assertFalse(
            RuntimeWakePolicy.shouldKeepForegroundScreenOn(
                mode = ForegroundKeepScreenMode.ALWAYS,
                onlyWhenRunning = false,
                appVisible = false,
                charging = true,
                taskRunning = true,
            ),
        )
        assertFalse(
            RuntimeWakePolicy.shouldKeepForegroundScreenOn(
                mode = ForegroundKeepScreenMode.CHARGING,
                onlyWhenRunning = false,
                appVisible = true,
                charging = false,
                taskRunning = true,
            ),
        )
        assertTrue(
            RuntimeWakePolicy.shouldKeepForegroundScreenOn(
                mode = ForegroundKeepScreenMode.CHARGING,
                onlyWhenRunning = false,
                appVisible = true,
                charging = true,
                taskRunning = false,
            ),
        )
        assertFalse(
            RuntimeWakePolicy.shouldKeepForegroundScreenOn(
                mode = ForegroundKeepScreenMode.CHARGING,
                onlyWhenRunning = true,
                appVisible = true,
                charging = true,
                taskRunning = false,
            ),
        )
        assertTrue(
            RuntimeWakePolicy.shouldKeepForegroundScreenOn(
                mode = ForegroundKeepScreenMode.CHARGING,
                onlyWhenRunning = true,
                appVisible = true,
                charging = true,
                taskRunning = true,
            ),
        )
        assertFalse(
            RuntimeWakePolicy.shouldKeepForegroundScreenOn(
                mode = ForegroundKeepScreenMode.ALWAYS,
                onlyWhenRunning = true,
                appVisible = true,
                charging = false,
                taskRunning = false,
            ),
        )
        assertTrue(
            RuntimeWakePolicy.shouldKeepForegroundScreenOn(
                mode = ForegroundKeepScreenMode.ALWAYS,
                onlyWhenRunning = true,
                appVisible = true,
                charging = false,
                taskRunning = true,
            ),
        )
    }

    @Test
    fun `computes idle dim delay from system screen timeout clamped to 15-45s`() {
        assertEquals(45_000L, RuntimeWakePolicy.computeIdleDimDelayMs(0L))
        assertEquals(45_000L, RuntimeWakePolicy.computeIdleDimDelayMs(-1L))
        assertEquals(15_000L, RuntimeWakePolicy.computeIdleDimDelayMs(15_000L))
        assertEquals(22_500L, RuntimeWakePolicy.computeIdleDimDelayMs(30_000L))
        assertEquals(45_000L, RuntimeWakePolicy.computeIdleDimDelayMs(60_000L))
        assertEquals(45_000L, RuntimeWakePolicy.computeIdleDimDelayMs(300_000L))
    }

    @Test
    fun `handheld gyro probe ignores stationary desk and single bump, detects handheld micro-motion`() {
        val desk = HandheldMotionDetector(isGyroscope = true)
        repeat(10) { assertFalse(desk.onSample(0.002f, -0.003f, 0.001f)) }
        assertFalse(desk.detected)

        val singleBump = HandheldMotionDetector(isGyroscope = true)
        assertFalse(singleBump.onSample(0.08f, 0f, 0f))
        repeat(5) { assertFalse(singleBump.onSample(0.001f, 0.001f, 0.001f)) }
        assertFalse(singleBump.detected)

        val handheld = HandheldMotionDetector(isGyroscope = true)
        assertFalse(handheld.onSample(0.05f, 0f, 0f))
        assertTrue(handheld.onSample(0f, 0.05f, 0f))
        assertTrue(handheld.detected)
    }

    @Test
    fun `handheld accelerometer fallback detects delta motion and ignores flat rest and single bump`() {
        val flat = HandheldMotionDetector(isGyroscope = false)
        repeat(8) { assertFalse(flat.onSample(0.01f, 0.02f, 9.81f)) }
        assertFalse(flat.detected)

        val singleBump = HandheldMotionDetector(isGyroscope = false)
        assertFalse(singleBump.onSample(0f, 0f, 9.81f))
        assertFalse(singleBump.onSample(0.30f, 0f, 9.81f))
        repeat(5) { assertFalse(singleBump.onSample(0f, 0f, 9.81f)) }
        assertFalse(singleBump.detected)

        val largeSingleBump = HandheldMotionDetector(isGyroscope = false)
        assertFalse(largeSingleBump.onSample(0f, 0f, 9.81f))
        assertFalse(largeSingleBump.onSample(4.0f, 0f, 9.81f))
        repeat(5) { assertFalse(largeSingleBump.onSample(0f, 0f, 9.81f)) }
        assertFalse(largeSingleBump.detected)

        val nonFinite = HandheldMotionDetector(isGyroscope = false)
        assertFalse(nonFinite.onSample(Float.NaN, 0f, 9.81f))
        assertFalse(nonFinite.onSample(0f, Float.POSITIVE_INFINITY, 9.81f))
        assertFalse(nonFinite.onSample(0f, 0f, 9.81f))
        assertFalse(nonFinite.onSample(0f, 0f, 9.81f))
        assertFalse(nonFinite.detected)

        val handheld = HandheldMotionDetector(isGyroscope = false)
        assertFalse(handheld.onSample(0.0f, 4.0f, 8.9f))
        assertFalse(handheld.onSample(0.3f, 4.1f, 8.9f))
        assertTrue(handheld.onSample(0.0f, 4.4f, 8.9f))
        assertTrue(handheld.detected)
    }

    @Test
    fun `accelerometer ignores a first frame bump and still detects sustained motion`() {
        val detector = HandheldMotionDetector(isGyroscope = false)
        assertFalse(detector.onSample(0f, 0f, 13.81f))
        assertFalse(detector.onSample(0f, 0f, 9.81f))
        repeat(5) { assertFalse(detector.onSample(0.01f, 0f, 9.80f)) }
        assertFalse(detector.onSample(0f, 0.3f, 9.81f))
        assertTrue(detector.onSample(0f, 0.4f, 9.81f))
    }

    @Test
    fun `accelerometer does not accumulate isolated spikes across rest samples`() {
        val detector = HandheldMotionDetector(isGyroscope = false)
        repeat(3) {
            assertFalse(detector.onSample(0f, 0f, 9.81f))
            assertFalse(detector.onSample(0.3f, 0f, 9.81f))
            assertFalse(detector.onSample(0f, 0f, 9.81f))
        }
    }

    @Test
    fun `dims foreground screen only while keep-screen-on and dim-when-idle are both active and elapsed`() {
        assertFalse(RuntimeWakePolicy.shouldDimForegroundScreen(false, true, 60_000L, 45_000L))
        assertFalse(RuntimeWakePolicy.shouldDimForegroundScreen(true, false, 60_000L, 45_000L))
        assertFalse(RuntimeWakePolicy.shouldDimForegroundScreen(true, true, 44_999L, 45_000L))
        assertTrue(RuntimeWakePolicy.shouldDimForegroundScreen(true, true, 45_000L, 45_000L))
    }
}
