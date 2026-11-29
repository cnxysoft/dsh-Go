package io.github.ccch1mneyyy.dsh_app.notify

import kotlin.math.PI
import kotlin.math.exp
import kotlin.math.roundToInt
import kotlin.math.sin

/** When the in-app gentle completion chime is allowed to play. */
internal enum class NotifyChimeMode(val wire: String) {
    /** Never play the in-app chime. */
    OFF("off"),

    /** Play only while foreground keep-screen-on / idle-dim was active (avoids doubling system notifications). */
    KEEP_AWAKE("keepAwake"),

    /** Play whenever the user is not watching a bright foreground chat (background, locked, or dimmed). */
    UNATTENDED("unattended"),
    ;

    companion object {
        fun parse(wire: String?): NotifyChimeMode = when (wire) {
            OFF.wire -> OFF
            KEEP_AWAKE.wire -> KEEP_AWAKE
            UNATTENDED.wire -> UNATTENDED
            else -> UNATTENDED
        }
    }
}

/** Independent gain preset applied on top of Android's notification audio stream. */
internal enum class NotifyChimeVolume(val wire: String, val gain: Float) {
    LOW("low", 0.28f),
    MEDIUM("medium", 0.58f),
    HIGH("high", 0.92f),
    ;

    companion object {
        fun parse(wire: String?): NotifyChimeVolume = when (wire) {
            LOW.wire -> LOW
            HIGH.wire -> HIGH
            else -> MEDIUM
        }
    }
}

/** Pure policy and PCM synthesizer for the in-app task notification chime (JVM-testable). */
internal object NotifyChimePolicy {
    /** Minimum interval between automatic chimes so rapid bursts never spam. */
    const val COOLDOWN_MS = 2_000L

    /** Quiet-hours window: 22:00 through 06:59 local time. */
    const val QUIET_START_HOUR = 22
    const val QUIET_END_HOUR = 7

    fun isQuietHour(hourOfDay: Int): Boolean =
        hourOfDay >= QUIET_START_HOUR || hourOfDay < QUIET_END_HOUR

    fun shouldPlay(
        mode: NotifyChimeMode,
        quietHoursEnabled: Boolean,
        hourOfDay: Int,
        inForeground: Boolean,
        screenLockedOrOff: Boolean,
        screenDimmed: Boolean,
        keepScreenActiveRecently: Boolean,
        inVoiceOrCall: Boolean,
        ringerNormal: Boolean,
        dndBlocking: Boolean,
        nowMs: Long,
        lastPlayedAtMs: Long,
        preview: Boolean = false,
    ): Boolean {
        if (!ringerNormal || dndBlocking || inVoiceOrCall) return false
        if (preview) return true
        if (mode == NotifyChimeMode.OFF) return false
        if (quietHoursEnabled && isQuietHour(hourOfDay)) return false
        if (lastPlayedAtMs > 0L && nowMs - lastPlayedAtMs in 0L until COOLDOWN_MS) return false
        return when (mode) {
            NotifyChimeMode.OFF -> false
            NotifyChimeMode.KEEP_AWAKE -> inForeground && !screenLockedOrOff && (keepScreenActiveRecently || screenDimmed)
            NotifyChimeMode.UNATTENDED -> !inForeground || screenLockedOrOff || screenDimmed
        }
    }

    /**
     * Synthesizes a soft 0.28 s bell-like dual-harmonic chime (A5 880 Hz + E6 1318.5 Hz)
     * with a 5 ms click-free attack and smooth exponential decay.
     */
    fun synthesizeChimePcm16(
        sampleRate: Int = 24_000,
        durationMs: Int = 280,
        gain: Float = NotifyChimeVolume.MEDIUM.gain,
    ): ShortArray {
        val count = ((sampleRate.toLong() * durationMs) / 1000L).toInt().coerceAtLeast(1)
        val clampedGain = gain.coerceIn(0f, 1f)
        val attackSamples = (sampleRate * 5 / 1000).coerceAtLeast(1)
        val out = ShortArray(count)
        for (i in 0 until count) {
            val t = i.toDouble() / sampleRate.toDouble()
            val attack = if (i < attackSamples) i.toDouble() / attackSamples.toDouble() else 1.0
            val fundamental = sin(2.0 * PI * 880.0 * t) * exp(-11.5 * t)
            val overtone = 0.35 * sin(2.0 * PI * 1318.5 * t) * exp(-16.0 * t)
            val sample = (fundamental + overtone) * attack * clampedGain * 0.72
            val scaled = (sample * Short.MAX_VALUE).roundToInt().coerceIn(Short.MIN_VALUE.toInt(), Short.MAX_VALUE.toInt())
            out[i] = scaled.toShort()
        }
        return out
    }
}
