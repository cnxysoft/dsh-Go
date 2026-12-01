package io.github.ccch1mneyyy.dsh_app.notify

import android.app.KeyguardManager
import android.app.NotificationManager
import android.content.Context
import android.media.AudioAttributes
import android.media.AudioFormat
import android.media.AudioManager
import android.media.AudioTrack
import android.os.Build
import android.os.PowerManager
import android.os.SystemClock
import io.github.ccch1mneyyy.dsh_app.MainActivity
import java.util.Calendar
import java.util.concurrent.Executors
import java.util.concurrent.atomic.AtomicBoolean

/**
 * Plays a short, gentle in-app chime over Android's notification stream when a task finishes
 * or needs attention and nobody is actively watching a bright chat screen.
 *
 * Audio source generation is isolated behind [ChimeSource] so future custom sounds or built-in
 * tone presets can plug in cleanly without changing trigger or DND rules.
 */
internal class NotifyChimePlayer(private val app: Context) {
    internal interface ChimeSource {
        fun sampleRate(): Int
        fun pcm16(volume: NotifyChimeVolume): ShortArray
    }

    private object DefaultBellSource : ChimeSource {
        private const val RATE = 24_000
        override fun sampleRate(): Int = RATE
        override fun pcm16(volume: NotifyChimeVolume): ShortArray =
            NotifyChimePolicy.synthesizeChimePcm16(sampleRate = RATE, durationMs = 380, gain = volume.gain)
    }

    private val source: ChimeSource = DefaultBellSource
    private val audio = app.getSystemService(Context.AUDIO_SERVICE) as AudioManager
    private val nm = app.getSystemService(Context.NOTIFICATION_SERVICE) as NotificationManager
    private val power = app.getSystemService(Context.POWER_SERVICE) as PowerManager
    private val keyguard = app.getSystemService(Context.KEYGUARD_SERVICE) as KeyguardManager
    private val worker = Executors.newSingleThreadExecutor { r ->
        Thread(r, "dsh-notify-chime").apply { isDaemon = true }
    }
    private val guard = Any()
    private val playing = AtomicBoolean(false)
    @Volatile private var closed = false
    private var lastPlayedAtMs = 0L

    fun close() {
        closed = true
        worker.shutdownNow()
    }

    fun maybePlay(
        modeWire: String?,
        volumeWire: String?,
        quietHoursEnabled: Boolean,
        preview: Boolean = false,
    ): Boolean {
        if (closed) return false
        val mode = NotifyChimeMode.parse(modeWire)
        val volume = NotifyChimeVolume.parse(volumeWire)
        val nowMs = SystemClock.elapsedRealtime()
        val hour = Calendar.getInstance().get(Calendar.HOUR_OF_DAY)
        val screenLockedOrOff = !power.isInteractive || keyguard.isKeyguardLocked
        val inVoiceOrCall = audio.mode == AudioManager.MODE_IN_CALL ||
            audio.mode == AudioManager.MODE_IN_COMMUNICATION ||
            audio.mode == AudioManager.MODE_RINGTONE
        val ringerNormal = audio.ringerMode == AudioManager.RINGER_MODE_NORMAL
        val dndBlocking = Build.VERSION.SDK_INT >= Build.VERSION_CODES.M &&
            nm.currentInterruptionFilter != NotificationManager.INTERRUPTION_FILTER_ALL &&
            nm.currentInterruptionFilter != NotificationManager.INTERRUPTION_FILTER_UNKNOWN

        val allowed = synchronized(guard) {
            val ok = NotifyChimePolicy.shouldPlay(
                mode = mode,
                quietHoursEnabled = quietHoursEnabled,
                hourOfDay = hour,
                inForeground = MainActivity.inForeground,
                screenLockedOrOff = screenLockedOrOff,
                screenDimmed = MainActivity.isScreenDimmed,
                keepScreenActiveRecently = MainActivity.wasKeepScreenActiveRecently(),
                inVoiceOrCall = inVoiceOrCall,
                ringerNormal = ringerNormal,
                dndBlocking = dndBlocking,
                nowMs = nowMs,
                lastPlayedAtMs = lastPlayedAtMs,
                preview = preview,
            )
            if (ok && !preview) lastPlayedAtMs = nowMs
            ok
        }
        if (!allowed) return false
        if (!playing.compareAndSet(false, true)) return false
        return try {
            worker.execute { playOnce(volume) }
            true
        } catch (_: Exception) {
            playing.set(false)
            false
        }
    }

    private fun playOnce(volume: NotifyChimeVolume) {
        val pcm = source.pcm16(volume)
        val sampleRate = source.sampleRate()
        val byteLen = pcm.size * 2
        val attrs = AudioAttributes.Builder()
            .setUsage(AudioAttributes.USAGE_NOTIFICATION)
            .setContentType(AudioAttributes.CONTENT_TYPE_SONIFICATION)
            .build()
        val format = AudioFormat.Builder()
            .setSampleRate(sampleRate)
            .setEncoding(AudioFormat.ENCODING_PCM_16BIT)
            .setChannelMask(AudioFormat.CHANNEL_OUT_MONO)
            .build()
        var track: AudioTrack? = null
        try {
            track = AudioTrack.Builder()
                .setAudioAttributes(attrs)
                .setAudioFormat(format)
                .setTransferMode(AudioTrack.MODE_STATIC)
                .setBufferSizeInBytes(byteLen)
                .build()
            if (track.state == AudioTrack.STATE_UNINITIALIZED) return
            val written = track.write(pcm, 0, pcm.size)
            if (written <= 0 || track.state != AudioTrack.STATE_INITIALIZED) return
            track.play()
            val sleepMs = (pcm.size.toLong() * 1000L / sampleRate.toLong()) + 120L
            Thread.sleep(sleepMs)
        } catch (_: Exception) {
            // Best-effort chime: never crash on audio-server contention.
        } finally {
            playing.set(false)
            runCatching { track?.stop() }
            runCatching { track?.release() }
        }
    }
}
