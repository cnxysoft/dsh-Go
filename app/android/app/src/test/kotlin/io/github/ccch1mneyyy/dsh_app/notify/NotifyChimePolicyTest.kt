package io.github.ccch1mneyyy.dsh_app.notify

import org.junit.Assert.assertEquals
import org.junit.Assert.assertFalse
import org.junit.Assert.assertTrue
import org.junit.Test

class NotifyChimePolicyTest {
    @Test
    fun `parses mode and volume with sane defaults`() {
        assertEquals(NotifyChimeMode.UNATTENDED, NotifyChimeMode.parse(null))
        assertEquals(NotifyChimeMode.OFF, NotifyChimeMode.parse("off"))
        assertEquals(NotifyChimeMode.KEEP_AWAKE, NotifyChimeMode.parse("keepAwake"))
        assertEquals(NotifyChimeMode.UNATTENDED, NotifyChimeMode.parse("unattended"))
        assertEquals(NotifyChimeMode.ALWAYS, NotifyChimeMode.parse("always"))

        assertEquals(NotifyChimeVolume.MEDIUM, NotifyChimeVolume.parse(null))
        assertEquals(NotifyChimeVolume.LOW, NotifyChimeVolume.parse("low"))
        assertEquals(NotifyChimeVolume.HIGH, NotifyChimeVolume.parse("high"))
    }

    @Test
    fun `quiet hours cover 22-00 through 06-59`() {
        assertFalse(NotifyChimePolicy.isQuietHour(21))
        assertTrue(NotifyChimePolicy.isQuietHour(22))
        assertTrue(NotifyChimePolicy.isQuietHour(23))
        assertTrue(NotifyChimePolicy.isQuietHour(0))
        assertTrue(NotifyChimePolicy.isQuietHour(6))
        assertFalse(NotifyChimePolicy.isQuietHour(7))
    }

    @Test
    fun `unattended mode stays silent on bright foreground and rings when dimmed, locked, or background`() {
        assertFalse(
            NotifyChimePolicy.shouldPlay(
                mode = NotifyChimeMode.UNATTENDED,
                quietHoursEnabled = true,
                hourOfDay = 14,
                inForeground = true,
                screenLockedOrOff = false,
                screenDimmed = false,
                keepScreenActiveRecently = true,
                inVoiceOrCall = false,
                ringerNormal = true,
                dndBlocking = false,
                nowMs = 10_000L,
                lastPlayedAtMs = 0L,
            ),
        )
        assertTrue(
            NotifyChimePolicy.shouldPlay(
                mode = NotifyChimeMode.UNATTENDED,
                quietHoursEnabled = true,
                hourOfDay = 14,
                inForeground = true,
                screenLockedOrOff = false,
                screenDimmed = true,
                keepScreenActiveRecently = false,
                inVoiceOrCall = false,
                ringerNormal = true,
                dndBlocking = false,
                nowMs = 10_000L,
                lastPlayedAtMs = 0L,
            ),
        )
        assertTrue(
            NotifyChimePolicy.shouldPlay(
                mode = NotifyChimeMode.UNATTENDED,
                quietHoursEnabled = true,
                hourOfDay = 14,
                inForeground = false,
                screenLockedOrOff = false,
                screenDimmed = false,
                keepScreenActiveRecently = false,
                inVoiceOrCall = false,
                ringerNormal = true,
                dndBlocking = false,
                nowMs = 10_000L,
                lastPlayedAtMs = 0L,
            ),
        )
        assertTrue(
            NotifyChimePolicy.shouldPlay(
                mode = NotifyChimeMode.UNATTENDED,
                quietHoursEnabled = true,
                hourOfDay = 14,
                inForeground = true,
                screenLockedOrOff = true,
                screenDimmed = false,
                keepScreenActiveRecently = false,
                inVoiceOrCall = false,
                ringerNormal = true,
                dndBlocking = false,
                nowMs = 10_000L,
                lastPlayedAtMs = 0L,
            ),
        )
    }

    @Test
    fun `keepAwake mode rings only during foreground keep-screen or dim and yields background to system`() {
        assertFalse(
            NotifyChimePolicy.shouldPlay(
                mode = NotifyChimeMode.KEEP_AWAKE,
                quietHoursEnabled = false,
                hourOfDay = 14,
                inForeground = false,
                screenLockedOrOff = false,
                screenDimmed = false,
                keepScreenActiveRecently = true,
                inVoiceOrCall = false,
                ringerNormal = true,
                dndBlocking = false,
                nowMs = 10_000L,
                lastPlayedAtMs = 0L,
            ),
        )
        assertTrue(
            NotifyChimePolicy.shouldPlay(
                mode = NotifyChimeMode.KEEP_AWAKE,
                quietHoursEnabled = false,
                hourOfDay = 14,
                inForeground = true,
                screenLockedOrOff = false,
                screenDimmed = false,
                keepScreenActiveRecently = true,
                inVoiceOrCall = false,
                ringerNormal = true,
                dndBlocking = false,
                nowMs = 10_000L,
                lastPlayedAtMs = 0L,
            ),
        )
        assertFalse(
            NotifyChimePolicy.shouldPlay(
                mode = NotifyChimeMode.KEEP_AWAKE,
                quietHoursEnabled = false,
                hourOfDay = 14,
                inForeground = true,
                screenLockedOrOff = false,
                screenDimmed = false,
                keepScreenActiveRecently = false,
                inVoiceOrCall = false,
                ringerNormal = true,
                dndBlocking = false,
                nowMs = 10_000L,
                lastPlayedAtMs = 0L,
            ),
        )
    }

    @Test
    fun `respects DND, mute, voice calls, quiet hours, and cooldown while preview bypasses quiet hours`() {
        assertFalse(
            NotifyChimePolicy.shouldPlay(
                mode = NotifyChimeMode.UNATTENDED,
                quietHoursEnabled = true,
                hourOfDay = 23,
                inForeground = false,
                screenLockedOrOff = false,
                screenDimmed = false,
                keepScreenActiveRecently = false,
                inVoiceOrCall = false,
                ringerNormal = true,
                dndBlocking = false,
                nowMs = 10_000L,
                lastPlayedAtMs = 0L,
            ),
        )
        assertTrue(
            NotifyChimePolicy.shouldPlay(
                mode = NotifyChimeMode.UNATTENDED,
                quietHoursEnabled = true,
                hourOfDay = 23,
                inForeground = true,
                screenLockedOrOff = false,
                screenDimmed = false,
                keepScreenActiveRecently = false,
                inVoiceOrCall = false,
                ringerNormal = true,
                dndBlocking = false,
                nowMs = 10_000L,
                lastPlayedAtMs = 9_500L,
                preview = true,
            ),
        )
        assertFalse(
            NotifyChimePolicy.shouldPlay(
                mode = NotifyChimeMode.UNATTENDED,
                quietHoursEnabled = false,
                hourOfDay = 14,
                inForeground = false,
                screenLockedOrOff = false,
                screenDimmed = false,
                keepScreenActiveRecently = false,
                inVoiceOrCall = true,
                ringerNormal = true,
                dndBlocking = false,
                nowMs = 10_000L,
                lastPlayedAtMs = 0L,
            ),
        )
        assertFalse(
            NotifyChimePolicy.shouldPlay(
                mode = NotifyChimeMode.UNATTENDED,
                quietHoursEnabled = false,
                hourOfDay = 14,
                inForeground = false,
                screenLockedOrOff = false,
                screenDimmed = false,
                keepScreenActiveRecently = false,
                inVoiceOrCall = false,
                ringerNormal = false,
                dndBlocking = false,
                nowMs = 10_000L,
                lastPlayedAtMs = 0L,
            ),
        )
        assertFalse(
            NotifyChimePolicy.shouldPlay(
                mode = NotifyChimeMode.UNATTENDED,
                quietHoursEnabled = false,
                hourOfDay = 14,
                inForeground = false,
                screenLockedOrOff = false,
                screenDimmed = false,
                keepScreenActiveRecently = false,
                inVoiceOrCall = false,
                ringerNormal = true,
                dndBlocking = true,
                nowMs = 10_000L,
                lastPlayedAtMs = 0L,
            ),
        )
        assertFalse(
            NotifyChimePolicy.shouldPlay(
                mode = NotifyChimeMode.UNATTENDED,
                quietHoursEnabled = false,
                hourOfDay = 14,
                inForeground = false,
                screenLockedOrOff = false,
                screenDimmed = false,
                keepScreenActiveRecently = false,
                inVoiceOrCall = false,
                ringerNormal = true,
                dndBlocking = false,
                nowMs = 11_000L,
                lastPlayedAtMs = 10_000L,
            ),
        )
    }

    @Test
    fun `always mode rings on bright foreground and still obeys quiet hours and DND`() {
        assertTrue(
            NotifyChimePolicy.shouldPlay(
                mode = NotifyChimeMode.ALWAYS,
                quietHoursEnabled = true,
                hourOfDay = 14,
                inForeground = true,
                screenLockedOrOff = false,
                screenDimmed = false,
                keepScreenActiveRecently = false,
                inVoiceOrCall = false,
                ringerNormal = true,
                dndBlocking = false,
                nowMs = 10_000L,
                lastPlayedAtMs = 0L,
            ),
        )
        assertFalse(
            NotifyChimePolicy.shouldPlay(
                mode = NotifyChimeMode.ALWAYS,
                quietHoursEnabled = true,
                hourOfDay = 23,
                inForeground = true,
                screenLockedOrOff = false,
                screenDimmed = false,
                keepScreenActiveRecently = false,
                inVoiceOrCall = false,
                ringerNormal = true,
                dndBlocking = false,
                nowMs = 10_000L,
                lastPlayedAtMs = 0L,
            ),
        )
    }

    @Test
    fun `normalizes allowed cue names and defaults unknown cues to done`() {
        for (cue in listOf("done", "approval", "question", "error", "settle")) {
            assertEquals(cue, NotifyChimePolicy.normalizeCue(cue))
        }
        assertEquals("done", NotifyChimePolicy.normalizeCue(null))
        assertEquals("done", NotifyChimePolicy.normalizeCue("../etc/passwd"))
        assertEquals("done", NotifyChimePolicy.normalizeCue("send"))
    }
}
