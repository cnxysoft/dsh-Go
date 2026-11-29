package io.github.ccch1mneyyy.dsh_app.runtime

import android.app.AlarmManager
import android.app.PendingIntent
import android.content.BroadcastReceiver
import android.content.Context
import android.content.Intent
import android.os.Build

/** Android glue for [ScheduleAlarmCoordinator], backed by SharedPreferences and AlarmManager. */
internal object ScheduleWakeAndroid {
    private const val PREFS = "dsh_schedule_wake"
    private const val KEY_NEXT_WAKE_AT_MS = "next_wake_at_ms"
    private const val ALARM_REQUEST_CODE = 3085

    const val ACTION_ALARM = "io.github.ccch1mneyyy.dsh_app.SCHEDULE_WAKE_ALARM"

    fun canScheduleExactAlarms(context: Context): Boolean {
        if (Build.VERSION.SDK_INT < Build.VERSION_CODES.S) return true
        val alarms = context.getSystemService(Context.ALARM_SERVICE) as? AlarmManager ?: return false
        return runCatching { alarms.canScheduleExactAlarms() }.getOrDefault(false)
    }

    fun readNextWakeAtMs(context: Context): Long? {
        val prefs = context.applicationContext.getSharedPreferences(PREFS, Context.MODE_PRIVATE)
        if (!prefs.contains(KEY_NEXT_WAKE_AT_MS)) return null
        return prefs.getLong(KEY_NEXT_WAKE_AT_MS, -1L).takeIf { it > 0L }
    }

    fun coordinator(context: Context): ScheduleAlarmCoordinator {
        val app = context.applicationContext
        val prefs = app.getSharedPreferences(PREFS, Context.MODE_PRIVATE)
        val alarms = app.getSystemService(Context.ALARM_SERVICE) as AlarmManager
        val store = object : ScheduleAlarmStore {
            override fun readNextWakeAtMs(): Long? =
                if (prefs.contains(KEY_NEXT_WAKE_AT_MS)) prefs.getLong(KEY_NEXT_WAKE_AT_MS, -1L).takeIf { it > 0L } else null

            override fun writeNextWakeAtMs(epochMs: Long?) {
                prefs.edit().also { edit ->
                    if (epochMs == null) edit.remove(KEY_NEXT_WAKE_AT_MS) else edit.putLong(KEY_NEXT_WAKE_AT_MS, epochMs)
                }.apply()
            }
        }
        val backend = object : ScheduleAlarmBackend {
            override fun canScheduleExact(): Boolean = canScheduleExactAlarms(app)

            override fun setExactAllowWhileIdle(triggerAtMs: Long) {
                val pending = alarmPendingIntent(app)
                try {
                    alarms.setExactAndAllowWhileIdle(AlarmManager.RTC_WAKEUP, triggerAtMs, pending)
                } catch (_: SecurityException) {
                    alarms.setAndAllowWhileIdle(AlarmManager.RTC_WAKEUP, triggerAtMs, pending)
                }
            }

            override fun setInexactAllowWhileIdle(triggerAtMs: Long) {
                alarms.setAndAllowWhileIdle(AlarmManager.RTC_WAKEUP, triggerAtMs, alarmPendingIntent(app))
            }

            override fun cancel() {
                val pending = alarmPendingIntent(app)
                alarms.cancel(pending)
                pending.cancel()
            }
        }
        return ScheduleAlarmCoordinator(store, backend)
    }

    private fun alarmPendingIntent(context: Context): PendingIntent = PendingIntent.getBroadcast(
        context,
        ALARM_REQUEST_CODE,
        Intent(context, ScheduleWakeReceiver::class.java).setAction(ACTION_ALARM),
        PendingIntent.FLAG_IMMUTABLE or PendingIntent.FLAG_UPDATE_CURRENT,
    )
}

/**
 * Receives the scheduled wake alarm and system broadcasts (boot, package update, clock/timezone,
 * exact-alarm permission changes) to keep the single wake alarm synchronized.
 */
class ScheduleWakeReceiver : BroadcastReceiver() {
    override fun onReceive(context: Context, intent: Intent?) {
        val app = context.applicationContext
        when (intent?.action) {
            ScheduleWakeAndroid.ACTION_ALARM -> {
                val mode = AndroidBackgroundProtection.get(app).wakeMode
                if (mode != BackgroundWakeMode.SMART && !DshService.isRunning) return
                // Bridge the gap between onReceive() returning and DshService.onStartCommand() acquiring its lock.
                DshService.acquireWakeHandoff(app)
                val wakeIntent = Intent(app, DshService::class.java).setAction(DshService.ACTION_SCHEDULE_WAKE)
                val started = runCatching {
                    if (DshService.isRunning || Build.VERSION.SDK_INT < Build.VERSION_CODES.O) {
                        app.startService(wakeIntent)
                    } else {
                        app.startForegroundService(wakeIntent)
                    }
                }.isSuccess
                if (!started) DshService.releaseWakeHandoff()
            }
            Intent.ACTION_BOOT_COMPLETED,
            Intent.ACTION_MY_PACKAGE_REPLACED,
            Intent.ACTION_TIME_CHANGED,
            Intent.ACTION_TIMEZONE_CHANGED,
            AlarmManager.ACTION_SCHEDULE_EXACT_ALARM_PERMISSION_STATE_CHANGED,
            -> {
                val mode = AndroidBackgroundProtection.get(app).wakeMode
                if (DshService.isRunning) {
                    runCatching {
                        app.startService(Intent(app, DshService::class.java).setAction(DshService.ACTION_WAKE_RESYNC))
                    }
                } else {
                    ScheduleWakeAndroid.coordinator(app).rearmPersisted(mode, System.currentTimeMillis())
                }
            }
        }
    }
}
