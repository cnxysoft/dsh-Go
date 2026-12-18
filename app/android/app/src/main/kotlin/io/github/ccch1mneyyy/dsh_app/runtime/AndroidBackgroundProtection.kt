package io.github.ccch1mneyyy.dsh_app.runtime

import android.content.Context

/** Optional resources owned by a live local turn, never by the persisted preferences alone. Main thread only. */
internal class AndroidBackgroundProtection private constructor(private val app: Context) {
    private val prefs by lazy { app.getSharedPreferences("dsh_background_protection", Context.MODE_PRIVATE) }
    private var appVisible = false
    private var turnRunning = false
    private var localWorkRunning = false
    private var service: DshService? = null
    private val audio = SilentBackgroundAudio()
    private val location = ApproximateBackgroundLocation(app, { service?.setLocationForeground(it) == true }, ::refresh)
    private var audioFailed = false
    private var locationFailed = false

    val isLocalWorkRunning: Boolean get() = localWorkRunning
    private val audioEnabled get() = prefs.getBoolean("audio", false)
    private val locationEnabled get() = prefs.getBoolean("location", false)
    val wakeMode: BackgroundWakeMode get() = BackgroundWakeMode.parse(prefs.getString("wake_mode", null))
    val keepScreenMode: ForegroundKeepScreenMode get() = ForegroundKeepScreenMode.parse(prefs.getString("keep_screen_mode", null))
    val keepScreenOnlyWhenRunning: Boolean get() = prefs.getBoolean("keep_screen_only_running", true)
    val keepScreenDimWhenIdle: Boolean get() = prefs.getBoolean("keep_screen_dim_when_idle", false)
    val isAppVisible: Boolean get() = appVisible
    val isTurnRunning: Boolean get() = turnRunning
    @Volatile var onKeepScreenChanged: (() -> Unit)? = null
    val locationEnabledInSystem get() = location.enabledInSystem
    fun hasCoarseLocation(): Boolean = location.hasCoarseLocation()
    fun hasBackgroundLocation(): Boolean = location.hasBackgroundLocation()

    fun status(): Map<String, Any?> = mapOf(
        "supported" to true,
        "audioEnabled" to audioEnabled,
        "locationEnabled" to locationEnabled,
        "audioActive" to audio.isPlaying,
        "locationActive" to (location.isRegistered && locationEnabledInSystem && hasBackgroundLocation()),
        "locationAuthorization" to when {
            hasBackgroundLocation() -> "authorizedAlways"
            hasCoarseLocation() -> "authorizedWhenInUse"
            else -> "notDetermined"
        },
        "wakeMode" to wakeMode.wire,
        "keepScreenMode" to keepScreenMode.wire,
        "keepScreenOnlyWhenRunning" to keepScreenOnlyWhenRunning,
        "keepScreenDimWhenIdle" to keepScreenDimWhenIdle,
        "wakeLockHeld" to DshService.isWakeLockHeld,
        "exactAlarmGranted" to ScheduleWakeAndroid.canScheduleExactAlarms(app),
        "nextWakeAtMs" to ScheduleWakeAndroid.readNextWakeAtMs(app),
        "error" to when {
            locationEnabled && !locationEnabledInSystem -> LOCATION_DISABLED
            locationEnabled && locationFailed -> "android_background_location_unavailable"
            audioEnabled && audioFailed -> "android_background_audio_unavailable"
            else -> null
        },
    )

    fun setEnabled(
        audioEnabled: Boolean?,
        locationEnabled: Boolean?,
        wakeMode: String? = null,
        keepScreenMode: String? = null,
        keepScreenOnlyWhenRunning: Boolean? = null,
        keepScreenDimWhenIdle: Boolean? = null,
    ) {
        val parsedMode = wakeMode?.let(BackgroundWakeMode::parse)
        val parsedKeepScreen = keepScreenMode?.let(ForegroundKeepScreenMode::parse)
        val modeChanged = parsedMode != null && parsedMode != this.wakeMode
        val keepScreenChanged = (parsedKeepScreen != null && parsedKeepScreen != this.keepScreenMode) ||
            (keepScreenOnlyWhenRunning != null && keepScreenOnlyWhenRunning != this.keepScreenOnlyWhenRunning) ||
            (keepScreenDimWhenIdle != null && keepScreenDimWhenIdle != this.keepScreenDimWhenIdle)
        prefs.edit().also { edit ->
            audioEnabled?.let { edit.putBoolean("audio", it); audioFailed = false }
            locationEnabled?.let { edit.putBoolean("location", it); locationFailed = false }
            parsedMode?.let { edit.putString("wake_mode", it.wire) }
            parsedKeepScreen?.let { edit.putString("keep_screen_mode", it.wire) }
            keepScreenOnlyWhenRunning?.let { edit.putBoolean("keep_screen_only_running", it) }
            keepScreenDimWhenIdle?.let { edit.putBoolean("keep_screen_dim_when_idle", it) }
        }.apply()
        if (parsedMode == BackgroundWakeMode.ALWAYS_ON) {
            ScheduleWakeAndroid.coordinator(app).cancelOnly()
        }
        refresh()
        if (modeChanged) service?.onWakeSignalChanged(modeChanged = true)
        if (keepScreenChanged) onKeepScreenChanged?.invoke()
    }

    fun setAppVisible(visible: Boolean) {
        appVisible = visible
        refresh()
        service?.onWakeSignalChanged()
        onKeepScreenChanged?.invoke()
    }

    fun setTurnRunning(running: Boolean) {
        turnRunning = running
        refresh()
        service?.onWakeSignalChanged()
        onKeepScreenChanged?.invoke()
    }

    /** Tracks any live local turn regardless of selected shell host so WakeLock stays held. */
    fun setLocalWorkRunning(running: Boolean) {
        localWorkRunning = running
        service?.syncWakeLock()
    }

    fun attach(owner: DshService) {
        service = owner
        refresh()
    }

    fun detach(owner: DshService) {
        if (service !== owner) return
        audio.stop()
        location.stop()
        service = null
        turnRunning = false
        localWorkRunning = false
        onKeepScreenChanged?.invoke()
    }

    fun refresh() {
        val owner = service ?: return
        val active = turnRunning && !appVisible && RuntimeController.get(app).phase == RuntimeController.Phase.RUNNING
        if (active && audioEnabled) audioFailed = !audio.start() else audio.stop()
        if (active && locationEnabled && locationEnabledInSystem && hasBackgroundLocation()) {
            if (!location.isRegistered) locationFailed = !location.start()
        } else location.stop()
        owner.syncWakeLock()
    }

    companion object {
        const val LOCATION_DISABLED = "android_background_location_services_disabled"
        @Volatile private var instance: AndroidBackgroundProtection? = null
        fun peek(): AndroidBackgroundProtection? = instance
        fun get(context: Context): AndroidBackgroundProtection = instance
            ?: AndroidBackgroundProtection(context.applicationContext).also { instance = it }
    }
}
