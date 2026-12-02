package io.github.ccch1mneyyy.dsh_app.notify

/** When the in-app task chime is allowed to play. */
internal enum class NotifyChimeMode(val wire: String) {
    /** Never play task chimes (neither foreground nor background). */
    OFF("off"),

    /** Play only while foreground keep-screen-on / idle-dim was active (avoids doubling system notifications). */
    KEEP_AWAKE("keepAwake"),

    /** Play whenever the user is not watching a bright foreground chat (background, locked, or dimmed). */
    UNATTENDED("unattended"),

    /** Play for every task completion / attention event (foreground, dimmed, locked, or background). */
    ALWAYS("always"),
    ;

    companion object {
        fun parse(wire: String?): NotifyChimeMode = when (wire) {
            OFF.wire -> OFF
            KEEP_AWAKE.wire -> KEEP_AWAKE
            UNATTENDED.wire -> UNATTENDED
            ALWAYS.wire -> ALWAYS
            else -> UNATTENDED
        }
    }
}

/** Independent gain preset applied on top of Android's notification audio stream. */
internal enum class NotifyChimeVolume(val wire: String, val gain: Float) {
    LOW("low", 0.35f),
    MEDIUM("medium", 0.70f),
    HIGH("high", 1.00f),
    ;

    companion object {
        fun parse(wire: String?): NotifyChimeVolume = when (wire) {
            LOW.wire -> LOW
            HIGH.wire -> HIGH
            else -> MEDIUM
        }
    }
}

/** Pure policy and cue allowlist for the in-app task notification chime (JVM-testable). */
internal object NotifyChimePolicy {
    /** Minimum interval between automatic chimes so rapid bursts never spam. */
    const val COOLDOWN_MS = 2_000L

    /** Quiet-hours window: 22:00 through 06:59 local time. */
    const val QUIET_START_HOUR = 22
    const val QUIET_END_HOUR = 7

    /** Bundled upstream WAV cues under `flutter_assets/assets/sounds/<cue>.wav`. */
    private val ALLOWED_CUES = setOf("done", "approval", "question", "error", "settle")

    fun normalizeCue(wire: String?): String = if (wire in ALLOWED_CUES) wire!! else "done"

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
            NotifyChimeMode.ALWAYS -> true
        }
    }
}
