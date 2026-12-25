package io.github.ccch1mneyyy.dsh_app.companion

import android.app.AlarmManager
import android.app.Notification
import android.app.NotificationChannel
import android.app.NotificationManager
import android.content.Context
import android.media.AudioAttributes
import android.os.Build
import android.provider.Settings
import android.util.AtomicFile
import io.github.ccch1mneyyy.dsh_app.R
import io.github.ccch1mneyyy.dsh_app.i18n.AppStrings
import io.github.ccch1mneyyy.dsh_app.phone.SystemActions
import java.io.File
import java.io.FileNotFoundException
import java.io.RandomAccessFile
import java.util.UUID

/** 主进程只读平台能力；同一安装的任务库由独立原生进程访问。 */
internal object CompanionReminderPlatform {
    @Synchronized
    fun executorId(context: Context): String {
        val directory = context.noBackupFilesDir
        val identity = AtomicFile(File(directory, "companion-reminder-id"))
        // AtomicFile handles a torn write; the separate lock coordinates its two processes.
        RandomAccessFile(File(directory, "companion-reminder-id.lock"), "rw").channel.use { channel ->
            channel.lock().use {
                try {
                    val value = identity.openRead().bufferedReader(Charsets.UTF_8).use { it.readText() }
                    require(UUID.fromString(value).toString() == value) { "Invalid reminder installation identity" }
                    return value
                } catch (_: FileNotFoundException) {
                    val value = UUID.randomUUID().toString()
                    val output = identity.startWrite()
                    try {
                        output.write(value.toByteArray(Charsets.UTF_8))
                        output.fd.sync()
                        identity.finishWrite(output)
                    } catch (error: Exception) {
                        identity.failWrite(output)
                        throw error
                    }
                    // AtomicFile logs some commit failures instead of throwing.
                    check(identity.openRead().bufferedReader(Charsets.UTF_8).use { it.readText() } == value) {
                        "Reminder installation identity was not committed"
                    }
                    return value
                }
            }
        }
    }

    fun exactAlarms(alarms: AlarmManager): Boolean =
        Build.VERSION.SDK_INT < 31 || alarms.canScheduleExactAlarms()

    fun capabilities(context: Context): Map<String, Any> {
        val notifications = context.getSystemService(NotificationManager::class.java)
        val state = notificationState(context, notifications)
        return mapOf(
            "executorId" to executorId(context),
            "notifications" to (state.blockedReason == null),
            "appNotifications" to state.appEnabled,
            "channelNotifications" to state.channelEnabled,
            "groupNotifications" to state.groupEnabled,
            "channelSound" to state.sound,
            "channelVibration" to state.vibration,
            "exactAlarms" to exactAlarms(context.getSystemService(AlarmManager::class.java)),
        )
    }

    fun notificationState(context: Context, manager: NotificationManager): NotificationState {
        val channel = reminderChannel(context, manager)
        return NotificationState(
            channel.id,
            manager.areNotificationsEnabled(),
            channel.importance != NotificationManager.IMPORTANCE_NONE,
            groupEnabled(manager, channel),
            channel.importance >= NotificationManager.IMPORTANCE_DEFAULT && channel.sound != null,
            channel.importance >= NotificationManager.IMPORTANCE_DEFAULT && channel.shouldVibrate(),
        )
    }

    private fun reminderChannel(context: Context, manager: NotificationManager): NotificationChannel {
        manager.getNotificationChannel(CHANNEL_ID)?.let { return it }
        // An upgrade must honor a phone-reminder channel the user already silenced.
        val legacy = manager.getNotificationChannel(SystemActions.CHANNEL_NOTIFY)
        if (legacy != null && preserveLegacyChannel(legacy, groupEnabled(manager, legacy))) return legacy
        manager.createNotificationChannel(newChannel(context, legacy))
        return checkNotNull(manager.getNotificationChannel(CHANNEL_ID))
    }

    internal fun preserveLegacyChannel(channel: NotificationChannel, groupEnabled: Boolean): Boolean =
        channel.importance < NotificationManager.IMPORTANCE_DEFAULT || channel.sound == null || !groupEnabled

    internal fun newChannel(context: Context, legacy: NotificationChannel?): NotificationChannel =
        NotificationChannel(
            CHANNEL_ID,
            AppStrings.get(context, R.string.companion_reminder_channel),
            NotificationManager.IMPORTANCE_HIGH,
        ).apply {
            setSound(legacy?.sound ?: Settings.System.DEFAULT_NOTIFICATION_URI, AudioAttributes.Builder()
                .setUsage(AudioAttributes.USAGE_NOTIFICATION).build())
            enableVibration(true)
            lockscreenVisibility = Notification.VISIBILITY_PRIVATE
        }

    private fun groupEnabled(manager: NotificationManager, channel: NotificationChannel): Boolean {
        val group = channel.group ?: return true
        return Build.VERSION.SDK_INT < 28 || manager.getNotificationChannelGroup(group)?.isBlocked != true
    }

    data class NotificationState(
        val channelId: String,
        val appEnabled: Boolean,
        val channelEnabled: Boolean,
        val groupEnabled: Boolean,
        val sound: Boolean,
        val vibration: Boolean,
    ) {
        val blockedReason: String? get() = when {
            !appEnabled -> "notifications_disabled"
            !channelEnabled -> "notification_channel_disabled"
            !groupEnabled -> "notification_group_disabled"
            else -> null
        }
        val warning: String? get() = if (sound) null else "notification_channel_silent"
    }

    private const val CHANNEL_ID = "dsh-companion-reminders"
}
