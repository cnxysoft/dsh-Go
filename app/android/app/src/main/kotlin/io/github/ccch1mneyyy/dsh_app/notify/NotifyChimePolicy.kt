package io.github.ccch1mneyyy.dsh_app.notify

import kotlin.math.PI
import kotlin.math.cos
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
     * Synthesizes a warm, non-jarring 0.38 s rising two-note chime (C5 523.25 Hz -> G5 783.99 Hz)
     * with cosine-rounded attack and tail so it feels soft and unobtrusive rather than a sharp beep.
     */
    fun synthesizeChimePcm16(
        sampleRate: Int = 24_000,
        durationMs: Int = 380,
        gain: Float = NotifyChimeVolume.MEDIUM.gain,
    ): ShortArray {
        val count = ((sampleRate.toLong() * durationMs) / 1000L).toInt().coerceAtLeast(1)
        val clampedGain = gain.coerceIn(0f, 1f)
        val totalSec = count.toDouble() / sampleRate.toDouble()
        val fadeOutSec = 0.035
        val note2StartSec = 0.095
        val out = ShortArray(count)
        fun smoothAttack(t: Double, attackSec: Double): Double =
            if (t <= 0.0) 0.0
            else if (t < attackSec) 0.5 * (1.0 - cos(PI * t / attackSec))
            else 1.0
        for (i in 0 until count) {
            val t = i.toDouble() / sampleRate.toDouble()
            // Note 1: warm C5 with gentle 2nd harmonic
            val n1Env = smoothAttack(t, 0.016) * exp(-11.0 * t)
            val n1 = (sin(2.0 * PI * 523.25 * t) + 0.16 * sin(2.0 * PI * 1046.50 * t)) * n1Env
            // Note 2: soft rising G5 overlapping the first note's decay
            val n2 = if (t >= note2StartSec) {
                val t2 = t - note2StartSec
                val n2Env = smoothAttack(t2, 0.018) * exp(-8.5 * t2)
                (sin(2.0 * PI * 783.99 * t2) + 0.12 * sin(2.0 * PI * 1567.98 * t2)) * n2Env * 0.92
            } else 0.0
            val tailEnv = if (totalSec - t < fadeOutSec) {
                0.5 * (1.0 - cos(PI * ((totalSec - t).coerceAtLeast(0.0) / fadeOutSec)))
            } else 1.0
            val sample = (n1 + n2) * tailEnv * clampedGain * 0.52
            val scaled = (sample * Short.MAX_VALUE).roundToInt().coerceIn(Short.MIN_VALUE.toInt(), Short.MAX_VALUE.toInt())
            out[i] = scaled.toShort()
        }
        return out
    }
}
