package io.github.ccch1mneyyy.dsh_app

import android.Manifest
import android.content.BroadcastReceiver
import android.content.ComponentName
import android.content.Context
import android.content.Intent
import android.content.IntentFilter
import android.content.pm.PackageManager
import android.content.res.Configuration
import android.graphics.Color
import android.hardware.Sensor
import android.hardware.SensorEvent
import android.hardware.SensorEventListener
import android.hardware.SensorManager
import android.media.AudioManager
import android.net.Uri
import android.os.BatteryManager
import android.os.Build
import android.os.Bundle
import android.os.Handler
import android.os.Looper
import android.os.SystemClock
import android.provider.Settings
import android.view.Display
import android.view.KeyEvent
import android.view.MotionEvent
import android.view.Surface
import android.view.SurfaceHolder
import android.view.SurfaceView
import android.view.View
import android.view.ViewGroup
import android.view.WindowManager
import io.flutter.embedding.android.FlutterActivity
import io.flutter.embedding.engine.FlutterEngine
import io.flutter.embedding.engine.FlutterEngineCache
import io.flutter.plugin.common.MethodChannel
import io.github.ccch1mneyyy.dsh_app.companion.CompanionAssistant
import io.github.ccch1mneyyy.dsh_app.launch.LaunchScreen
import io.github.ccch1mneyyy.dsh_app.launch.LaunchThemeSync
import io.github.ccch1mneyyy.dsh_app.phone.PhoneControl
import io.github.ccch1mneyyy.dsh_app.remote.RemoteBackgroundService
import io.github.ccch1mneyyy.dsh_app.runtime.AndroidBackgroundProtection
import io.github.ccch1mneyyy.dsh_app.runtime.DshService
import io.github.ccch1mneyyy.dsh_app.runtime.ForegroundKeepScreenMode
import io.github.ccch1mneyyy.dsh_app.runtime.HandheldMotionDetector
import io.github.ccch1mneyyy.dsh_app.runtime.LaunchStart
import io.github.ccch1mneyyy.dsh_app.runtime.RuntimeWakePolicy
import io.github.ccch1mneyyy.dsh_app.text.CachedTextActions
import java.lang.ref.WeakReference
import java.util.TimeZone

class MainActivity : FlutterActivity() {
    private var appChannel: MethodChannel? = null
    private val assistantMain = Handler(Looper.getMainLooper())
    private var assistantYield: MethodChannel.Result? = null
    private val assistantYieldTimeout = Runnable { finishAssistantYield(false) }

    /** The selection toolbar's text actions, asked of the engine once (see [CachedTextActions]). */
    private var textActions: CachedTextActions? = null
    private var powerReceiver: BroadcastReceiver? = null
    private var started = false
    private var keepScreenHeld = false
    private var screenDimmed = false
    private var dimTimerScheduled = false
    private var touchActive = false
    private var lastActivityResetAtMs = 0L
    private var handheldProbeListener: SensorEventListener? = null
    private val dimMain = Handler(Looper.getMainLooper())
    private val handheldProbeTimeout = Runnable { finishHandheldProbe(handheld = false) }
    private val dimRunnable = Runnable {
        dimTimerScheduled = false
        if (!started || !inForeground || !keepScreenHeld || !AndroidBackgroundProtection.get(this).keepScreenDimWhenIdle) {
            return@Runnable
        }
        if (touchActive) {
            scheduleDimTimer()
            return@Runnable
        }
        startHandheldProbeBeforeDim()
    }

    /**
     * One engine per process, outliving this activity: swiping the app away from recents keeps
     * Dart running, and with it the event subscriptions behind turn-finished / needs-you
     * notifications. Plugins are registered once, with the engine.
     */
    override fun provideFlutterEngine(context: Context): FlutterEngine = DshFlutterEngine.getOrCreate(context)

    override fun shouldDestroyEngineWithHost(): Boolean = false

    /**
     * This activity's own <meta-data> (normal theme, Flutter deep linking off), whichever launcher
     * alias opened it: Flutter reads it for getComponentName(), which is the alias — that has
     * none of it, and is disabled once the user picks another 桌面图标 (icons/).
     */
    override fun getMetaData(): Bundle? =
        packageManager.getActivityInfo(ComponentName(this, MainActivity::class.java), PackageManager.GET_META_DATA).metaData

    override fun onCreate(savedInstanceState: Bundle?) {
        // 「打开 App 时自动启动」: DSH boots while Flutter starts, not after its first frame.
        LaunchStart.onActivityCreate(this)
        // 启动画面: the first activity of a cold start hands the system's launch window to Dart's.
        val launchVariant = LaunchScreen.onActivityCreate(this, coldDart = FlutterEngineCache.getInstance().get(ENGINE_ID) == null)
        // Recreated, or reopened from recents: the launch intent is an old notification tap or
        // link that was handled back then. Don't let the plugins route it again.
        if (savedInstanceState != null || intent.flags and Intent.FLAG_ACTIVITY_LAUNCHED_FROM_HISTORY != 0) {
            intent.action = Intent.ACTION_MAIN
            intent.replaceExtras(Bundle())
        }
        super.onCreate(savedInstanceState)
        // Fully transparent system bars, no OEM scrim behind the gesture handle.
        window.statusBarColor = Color.TRANSPARENT
        window.navigationBarColor = Color.TRANSPARENT
        if (Build.VERSION.SDK_INT >= Build.VERSION_CODES.Q) {
            window.isNavigationBarContrastEnforced = false
            window.isStatusBarContrastEnforced = false
        }
        if (Build.VERSION.SDK_INT >= Build.VERSION_CODES.R) window.setDecorFitsSystemWindows(false)
        // The app's sounds follow the media volume (feel/FeelPlugin.kt): Android 8 points idle volume
        // keys at the ringer, 9 and later already at media.
        if (Build.VERSION.SDK_INT < Build.VERSION_CODES.P) volumeControlStream = AudioManager.STREAM_MUSIC
        current = WeakReference(this)
        // After LaunchScreen read what this launch's splash showed: the next ones show the icon
        // (and launch screen) chosen now (Android 13+), off the UI thread.
        LaunchThemeSync.syncAsync(this, preReadVariant = launchVariant)
    }

    override fun onConfigurationChanged(newConfig: Configuration) {
        super.onConfigurationChanged(newConfig)
        cachedMaxMode = null
        // Light / dark: a custom launch screen's plain splash colour (the page's) may change with it.
        LaunchThemeSync.syncAsync(this)
        // The language: other apps' text actions are named in it.
        textActions?.forget()
    }

    override fun onStart() {
        startedCount++
        super.onStart()
        current = WeakReference(this)
        started = true
        RemoteBackgroundService.onHostStarted(applicationContext)
        val protection = AndroidBackgroundProtection.get(this)
        protection.onKeepScreenChanged = { runOnUiThread { applyKeepScreenOn() } }
        protection.setAppVisible(true)
        applyKeepScreenOn()
    }

    override fun onStop() {
        startedCount = (startedCount - 1).coerceAtLeast(0)
        RemoteBackgroundService.onHostStopped()
        started = false
        keepScreenHeld = false
        cancelDimAndRestore()
        unregisterPowerReceiver()
        window.clearFlags(WindowManager.LayoutParams.FLAG_KEEP_SCREEN_ON)
        if (current?.get() === this) {
            keepScreenHeldFlag = false
            val protection = AndroidBackgroundProtection.get(this)
            protection.onKeepScreenChanged = null
        }
        AndroidBackgroundProtection.get(this).setAppVisible(isStarted)
        super.onStop()
        PhoneControl.peek()?.onAppVisibilityChanged(resumed = false)
        finishAssistantYield(true)
    }

    override fun dispatchTouchEvent(ev: MotionEvent?): Boolean {
        val wasDimmed = screenDimmed
        if (wasDimmed) setWindowDimmed(false)
        when (ev?.actionMasked) {
            MotionEvent.ACTION_DOWN -> {
                // Pause the dim countdown while a finger is on the screen (zero timer churn during ACTION_MOVE).
                touchActive = true
                pauseDimTimerForTouch()
            }
            MotionEvent.ACTION_UP, MotionEvent.ACTION_CANCEL -> {
                touchActive = false
                if (keepScreenHeld && AndroidBackgroundProtection.get(this).keepScreenDimWhenIdle) {
                    scheduleDimTimer()
                }
            }
            else -> {
                // ACTION_MOVE / pointer events while touchActive stay timer-free.
                // If a stray non-DOWN/UP event arrives while not touching and cancels a live probe
                // or wakes a dimmed screen, re-arm the timer so idle-dim is never permanently disarmed.
                val cancelledProbe = handheldProbeListener != null
                if (cancelledProbe) cancelHandheldProbe()
                if (!touchActive && (cancelledProbe || wasDimmed) &&
                    keepScreenHeld && AndroidBackgroundProtection.get(this).keepScreenDimWhenIdle
                ) {
                    scheduleDimTimer()
                }
            }
        }
        return super.dispatchTouchEvent(ev)
    }

    override fun onWindowFocusChanged(hasFocus: Boolean) {
        super.onWindowFocusChanged(hasFocus)
        // Non-pausing overlays (notification shade, IME/context popup, split-screen focus switch)
        // can steal focus after ACTION_DOWN without delivering ACTION_CANCEL or onPause().
        if (!hasFocus && touchActive) {
            touchActive = false
            if (started && inForeground && keepScreenHeld &&
                AndroidBackgroundProtection.get(this).keepScreenDimWhenIdle &&
                !screenDimmed && !dimTimerScheduled && handheldProbeListener == null
            ) {
                scheduleDimTimer()
            }
        }
    }

    override fun dispatchGenericMotionEvent(ev: MotionEvent?): Boolean {
        if (ev?.actionMasked == MotionEvent.ACTION_SCROLL) onForegroundUserActivity(throttled = true)
        return super.dispatchGenericMotionEvent(ev)
    }

    override fun dispatchKeyEvent(event: KeyEvent?): Boolean {
        if (event?.action == KeyEvent.ACTION_DOWN) onForegroundUserActivity(throttled = false)
        return super.dispatchKeyEvent(event)
    }

    private fun pauseDimTimerForTouch() {
        cancelHandheldProbe()
        dimMain.removeCallbacks(dimRunnable)
        dimTimerScheduled = false
    }

    private fun onForegroundUserActivity(throttled: Boolean) {
        if (screenDimmed) setWindowDimmed(false)
        if (handheldProbeListener != null) cancelHandheldProbe()
        if (touchActive || !keepScreenHeld || !AndroidBackgroundProtection.get(this).keepScreenDimWhenIdle) return
        val now = SystemClock.elapsedRealtime()
        if (throttled && dimTimerScheduled && now - lastActivityResetAtMs < RuntimeWakePolicy.SCROLL_WHEEL_RESET_THROTTLE_MS) {
            return
        }
        lastActivityResetAtMs = now
        scheduleDimTimer()
    }

    private fun readSystemScreenOffTimeoutMs(): Long = runCatching {
        Settings.System.getLong(contentResolver, Settings.System.SCREEN_OFF_TIMEOUT)
    }.getOrDefault(60_000L)

    private fun setWindowDimmed(dim: Boolean) {
        if (screenDimmed == dim) return
        screenDimmed = dim
        if (current?.get() === this) isScreenDimmed = dim
        val attrs = window.attributes
        attrs.screenBrightness = if (dim) 0.01f else WindowManager.LayoutParams.BRIGHTNESS_OVERRIDE_NONE
        window.attributes = attrs
    }

    private fun scheduleDimTimer() {
        cancelHandheldProbe()
        dimMain.removeCallbacks(dimRunnable)
        dimTimerScheduled = true
        val delay = RuntimeWakePolicy.computeIdleDimDelayMs(readSystemScreenOffTimeoutMs())
        dimMain.postDelayed(dimRunnable, delay)
    }

    private fun startHandheldProbeBeforeDim() {
        cancelHandheldProbe()
        val mgr = getSystemService(Context.SENSOR_SERVICE) as? SensorManager
        val gyro = mgr?.getDefaultSensor(Sensor.TYPE_GYROSCOPE)
        val sensor = gyro ?: mgr?.getDefaultSensor(Sensor.TYPE_ACCELEROMETER)
        if (mgr == null || sensor == null) {
            setWindowDimmed(true)
            return
        }
        val detector = HandheldMotionDetector(isGyroscope = gyro != null)
        val listener = object : SensorEventListener {
            override fun onSensorChanged(event: SensorEvent) {
                if (handheldProbeListener !== this) return
                val v = event.values
                if (v.size >= 3 && detector.onSample(v[0], v[1], v[2])) {
                    finishHandheldProbe(handheld = true)
                }
            }
            override fun onAccuracyChanged(sensor: Sensor?, accuracy: Int) {}
        }
        val registered = runCatching {
            mgr.registerListener(listener, sensor, SensorManager.SENSOR_DELAY_UI, dimMain)
        }.getOrDefault(false)
        if (!registered) {
            setWindowDimmed(true)
            return
        }
        handheldProbeListener = listener
        dimMain.postDelayed(handheldProbeTimeout, RuntimeWakePolicy.HANDHELD_PROBE_WINDOW_MS)
    }

    private fun finishHandheldProbe(handheld: Boolean) {
        if (handheldProbeListener == null) return
        cancelHandheldProbe()
        if (!started || !inForeground || !keepScreenHeld || !AndroidBackgroundProtection.get(this).keepScreenDimWhenIdle) {
            return
        }
        if (handheld || touchActive) scheduleDimTimer() else setWindowDimmed(true)
    }

    private fun cancelHandheldProbe() {
        dimMain.removeCallbacks(handheldProbeTimeout)
        val listener = handheldProbeListener ?: return
        handheldProbeListener = null
        val mgr = getSystemService(Context.SENSOR_SERVICE) as? SensorManager
        runCatching { mgr?.unregisterListener(listener) }
    }

    private fun cancelDimAndRestore() {
        touchActive = false
        cancelHandheldProbe()
        dimMain.removeCallbacks(dimRunnable)
        dimTimerScheduled = false
        setWindowDimmed(false)
    }

    private fun isDeviceCharging(): Boolean {
        val battery = runCatching {
            registerReceiver(null, IntentFilter(Intent.ACTION_BATTERY_CHANGED))
        }.getOrNull() ?: return false
        return battery.getIntExtra(BatteryManager.EXTRA_PLUGGED, 0) != 0
    }

    private fun syncPowerReceiver(needChargingEvents: Boolean) {
        if (!needChargingEvents) {
            unregisterPowerReceiver()
            return
        }
        if (powerReceiver != null) return
        val receiver = object : BroadcastReceiver() {
            override fun onReceive(context: Context, intent: Intent) {
                applyKeepScreenOn()
            }
        }
        val filter = IntentFilter().apply {
            addAction(Intent.ACTION_POWER_CONNECTED)
            addAction(Intent.ACTION_POWER_DISCONNECTED)
        }
        val registered = runCatching {
            if (Build.VERSION.SDK_INT >= Build.VERSION_CODES.TIRAMISU) {
                registerReceiver(receiver, filter, Context.RECEIVER_NOT_EXPORTED)
            } else {
                @Suppress("UnspecifiedRegisterReceiverFlag")
                registerReceiver(receiver, filter)
            }
            true
        }.getOrDefault(false)
        if (registered) powerReceiver = receiver
    }

    private fun unregisterPowerReceiver() {
        val receiver = powerReceiver ?: return
        powerReceiver = null
        runCatching { unregisterReceiver(receiver) }
    }

    private fun applyKeepScreenOn() {
        val protection = AndroidBackgroundProtection.get(this)
        val mode = protection.keepScreenMode
        syncPowerReceiver(started && mode == ForegroundKeepScreenMode.CHARGING)
        val taskRunning = protection.isTurnRunning ||
            DshService.isEngineBusy ||
            PhoneControl.peek()?.liveTask() != null
        val keep = RuntimeWakePolicy.shouldKeepForegroundScreenOn(
            mode = mode,
            onlyWhenRunning = protection.keepScreenOnlyWhenRunning,
            appVisible = started,
            charging = mode == ForegroundKeepScreenMode.CHARGING && isDeviceCharging(),
            taskRunning = taskRunning,
        )
        val wasKeep = keepScreenHeld
        keepScreenHeld = keep
        keepScreenHeldFlag = keep
        if (keep || wasKeep) lastKeepScreenHeldAtMs = SystemClock.elapsedRealtime()
        if (keep) window.addFlags(WindowManager.LayoutParams.FLAG_KEEP_SCREEN_ON)
        else window.clearFlags(WindowManager.LayoutParams.FLAG_KEEP_SCREEN_ON)
        val dimEnabled = protection.keepScreenDimWhenIdle
        if (!dimEnabled) {
            cancelDimAndRestore()
        } else if (!keep) {
            // Stay dimmed until the system sleeps instead of flashing bright when a task ends.
            // Any touch, app switch, or sleep (onPause/onStop) immediately restores normal brightness.
            cancelHandheldProbe()
            dimMain.removeCallbacks(dimRunnable)
            dimTimerScheduled = false
        } else if (!touchActive && !screenDimmed && !dimTimerScheduled && handheldProbeListener == null) {
            scheduleDimTimer()
        }
    }

    override fun onResume() {
        super.onResume()
        io.github.ccch1mneyyy.dsh_app.companion.CompanionNoticesPlugin.refreshBindingIfEnabled(this)
        io.github.ccch1mneyyy.dsh_app.phone.background.BackgroundControl.peek()?.let { bg ->
            (PhoneControl.peek()?.background ?: bg).restoreKeptChannel()
        }
        PhoneControl.peek()?.onAppVisibilityChanged(resumed = true)
        inForeground = true
        // Another app may have been changed meanwhile.
        textActions?.forget()
        applyRefreshRate()
        if (keepScreenHeld && AndroidBackgroundProtection.get(this).keepScreenDimWhenIdle) {
            setWindowDimmed(false)
            scheduleDimTimer()
        }
    }

    /**
     * The window's preferred display mode, from the in-app refresh-rate setting.
     *
     * `preferredDisplayModeId = 0` means "no preference": the system picks, and its own
     * refresh-rate setting and power saving still decide. Apps that never ask stay at 60 or
     * 90 Hz on some 120 Hz phones (OriginOS, HyperOS, ColorOS); once an app does ask, those
     * systems show their per-app switch as an in-app setting – hence the setting in 设置 › 性能.
     *
     * auto: fastest mode while Flutter is producing frames, released after the last one.
     * max: pinned. system: never declared.
     */
    private fun applyRefreshRate() {
        val want = if (inForeground && (refreshMode == "max" || (refreshMode != "system" && framesActive))) {
            maxDisplayMode()
        } else null
        val target = want?.modeId ?: 0
        if (window.attributes.preferredDisplayModeId != target) {
            window.attributes = window.attributes.apply { preferredDisplayModeId = target }
        }
        if (Build.VERSION.SDK_INT < Build.VERSION_CODES.R) return
        val cached = votedView?.get()
        val view = if (cached != null && cached.isAttachedToWindow) {
            cached
        } else {
            flutterSurfaceView(findViewById<View>(FlutterActivity.FLUTTER_VIEW_ID)) ?: return
        }
        if (view !== cached) {
            votedView = WeakReference(view)
            // Coming back from the background, onResume runs before the surface is made again.
            view.holder.addCallback(object : SurfaceHolder.Callback {
                override fun surfaceCreated(holder: SurfaceHolder) = applyRefreshRate()
                override fun surfaceChanged(holder: SurfaceHolder, format: Int, width: Int, height: Int) {}
                override fun surfaceDestroyed(holder: SurfaceHolder) {}
            })
        }
        val surface = view.holder.surface
        if (surface.isValid) surface.setFrameRate(want?.refreshRate ?: 0f, Surface.FRAME_RATE_COMPATIBILITY_DEFAULT)
    }

    private fun maxDisplayMode(): Display.Mode? {
        @Suppress("DEPRECATION")
        val display = windowManager.defaultDisplay
        val now = display.mode
        val cached = cachedMaxMode
        if (cached != null && display.displayId == cachedDisplayId &&
            now.physicalWidth == cachedWidth && now.physicalHeight == cachedHeight) {
            return cached
        }
        val best = display.supportedModes
            .filter { it.physicalWidth == now.physicalWidth && it.physicalHeight == now.physicalHeight }
            .maxByOrNull { it.refreshRate }
        cachedDisplayId = display.displayId
        cachedWidth = now.physicalWidth
        cachedHeight = now.physicalHeight
        cachedMaxMode = best
        return best
    }

    private var cachedMaxMode: Display.Mode? = null
    private var cachedDisplayId: Int = Display.INVALID_DISPLAY
    private var cachedWidth: Int = 0
    private var cachedHeight: Int = 0

    /** Flutter's SurfaceView, which [applyRefreshRate] also votes on. */
    private var votedView: WeakReference<SurfaceView>? = null

    private fun flutterSurfaceView(view: View?): SurfaceView? {
        if (view is SurfaceView) return view
        if (view is ViewGroup) {
            for (index in 0 until view.childCount) {
                flutterSurfaceView(view.getChildAt(index))?.let { return it }
            }
        }
        return null
    }

    override fun onPause() {
        inForeground = false
        framesActive = false
        cancelDimAndRestore()
        applyRefreshRate()
        super.onPause()
        PhoneControl.peek()?.onAppVisibilityChanged(resumed = false)
    }

    private fun finishAssistantYield(stopped: Boolean) {
        assistantMain.removeCallbacks(assistantYieldTimeout)
        assistantYield?.success(stopped)
        assistantYield = null
    }

    /** Per activity: the handler acts on this activity, so it goes with it (see [cleanUpFlutterEngine]). */
    override fun configureFlutterEngine(flutterEngine: FlutterEngine) {
        super.configureFlutterEngine(flutterEngine)
        textActions = CachedTextActions.install(flutterEngine)
        appChannel = MethodChannel(flutterEngine.dartExecutor.binaryMessenger, "dsh/app")
        appChannel!!.setMethodCallHandler { call, result ->
            when (call.method) {
                "getTimeZoneId" -> result.success(TimeZone.getDefault().id)
                "companionAssistantStatus" -> result.success(mapOf(
                    "selected" to CompanionAssistant.selected(this),
                    "sharePage" to CompanionAssistant.sharePage(this),
                    "calendarAllowed" to (checkSelfPermission(Manifest.permission.READ_CALENDAR) == PackageManager.PERMISSION_GRANTED),
                ))
                "requestCompanionCalendar" -> {
                    requestPermissions(arrayOf(Manifest.permission.READ_CALENDAR), CALENDAR_PERMISSION_REQUEST)
                    result.success(null)
                }
                "openCompanionPermissions" -> {
                    startActivity(Intent(Settings.ACTION_APPLICATION_DETAILS_SETTINGS, Uri.fromParts("package", packageName, null)))
                    result.success(null)
                }
                "configureCompanionAssistantPage" -> {
                    CompanionAssistant.setSharePage(this, call.arguments as Boolean)
                    result.success(null)
                }
                "openCompanionAssistantSettings" -> result.success(CompanionAssistant.openSettings(this))
                "yieldCompanionAssistant" -> {
                    if (!inForeground) {
                        result.success(true)
                    } else {
                        assistantYield = result
                        if (moveTaskToBack(true)) assistantMain.postDelayed(assistantYieldTimeout, 2_000)
                        else finishAssistantYield(false)
                    }
                }
                "initializePairingScanner" -> {
                    try {
                        io.github.ccch1mneyyy.dsh_app.mlkit.MlKitRuntime.initialize(applicationContext)
                        result.success(null)
                    } catch (_: Exception) {
                        result.error("scanner_initialization_failed", "The barcode scanner could not be initialized", null)
                    }
                }
                // A browser sign-in finished (a Custom Tab on top of this task): clearing down
                // to this activity closes the tab and shows the app again.
                // 设置 → 性能 → 刷新率: auto | max | system, and whether Flutter is drawing.
                "setRefreshRateMode" -> {
                    when (call.argument<String>("mode")) {
                        "auto", "max", "system" -> refreshMode = call.argument<String>("mode")!!
                    }
                    applyRefreshRate()
                    result.success(null)
                }
                "setFrameActive" -> {
                    framesActive = call.argument<Boolean>("active") ?: framesActive
                    applyRefreshRate()
                    result.success(null)
                }
                "bringToFront" -> {
                    startActivity(
                        Intent(this, MainActivity::class.java)
                            .addFlags(Intent.FLAG_ACTIVITY_CLEAR_TOP or Intent.FLAG_ACTIVITY_SINGLE_TOP),
                    )
                    result.success(null)
                }
                else -> result.notImplemented()
            }
        }
    }

    override fun cleanUpFlutterEngine(flutterEngine: FlutterEngine) {
        finishAssistantYield(false)
        appChannel?.setMethodCallHandler(null)
        appChannel = null
        textActions = null
        votedView = null
        cachedMaxMode = null
        super.cleanUpFlutterEngine(flutterEngine)
    }

    // Back on the home screen sends the app to the background instead of finishing the activity
    // (Android 12's default for launcher roots): coming back finds it as it was.
    override fun popSystemNavigator(): Boolean = moveTaskToBack(true)

    /** Flutter produced motion frames recently (owned solely by RefreshRateService in auto mode). */
    private var framesActive = false

    companion object {
        private const val ENGINE_ID = "dsh-main"
        private const val CALENDAR_PERMISSION_REQUEST = 441

        /** 设置 › 性能 › 刷新率; the Flutter side owns the stored choice. */
        private var refreshMode = "auto"

        /** Number of started [MainActivity] instances (between onStart and onStop). */
        @Volatile var startedCount = 0
            private set

        /** The activity is started (visible even while a dialog pauses it). */
        val isStarted: Boolean get() = startedCount > 0

        /** The app is on screen (resumed). */
        @Volatile var inForeground = false
            private set

        /** True while [MainActivity]'s window is dimmed to minimum idle backlight. */
        @Volatile var isScreenDimmed = false
            private set

        @Volatile private var keepScreenHeldFlag = false
        @Volatile private var lastKeepScreenHeldAtMs = 0L

        /** True while foreground keep-screen-on is active or ended within [graceMs] (covers turn-end alert latency). */
        internal fun wasKeepScreenActiveRecently(graceMs: Long = 10_000L): Boolean {
            if (keepScreenHeldFlag || isScreenDimmed) return true
            val last = lastKeepScreenHeldAtMs
            if (last <= 0L) return false
            val elapsed = SystemClock.elapsedRealtime() - last
            return elapsed in 0L..graceMs
        }

        /** The activity now, for what needs one later (the splash theme of the next launches). */
        @Volatile var current: WeakReference<MainActivity>? = null
            private set
    }
}
