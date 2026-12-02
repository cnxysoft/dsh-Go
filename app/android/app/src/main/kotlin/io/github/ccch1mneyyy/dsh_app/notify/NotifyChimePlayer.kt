package io.github.ccch1mneyyy.dsh_app.notify

import android.app.KeyguardManager
import android.app.NotificationManager
import android.content.Context
import android.media.AudioAttributes
import android.media.AudioManager
import android.media.SoundPool
import android.os.Build
import android.os.PowerManager
import android.os.SystemClock
import io.github.ccch1mneyyy.dsh_app.MainActivity
import java.io.File
import java.util.Calendar
import java.util.concurrent.Executors

/**
 * Plays the bundled upstream task WAV cues (`assets/sounds/{done,approval,question,error,settle}.wav`)
 * via [SoundPool] under [NotifyChimePolicy] (mode, volume, quiet hours, ringer/DND/call guards).
 */
internal class NotifyChimePlayer(private val app: Context) {
    private data class PendingPlay(val gain: Float, val atMs: Long)

    private val audio = app.getSystemService(Context.AUDIO_SERVICE) as AudioManager
    private val nm = app.getSystemService(Context.NOTIFICATION_SERVICE) as NotificationManager
    private val power = app.getSystemService(Context.POWER_SERVICE) as PowerManager
    private val keyguard = app.getSystemService(Context.KEYGUARD_SERVICE) as KeyguardManager
    private val worker = Executors.newSingleThreadExecutor { r ->
        Thread(r, "dsh-notify-chime").apply { isDaemon = true }
    }
    private val guard = Any()
    private var pool: SoundPool? = null
    private val loadedCues = HashMap<String, Int>()
    private val readyIds = HashSet<Int>()
    private val pendingPlays = HashMap<Int, PendingPlay>()
    @Volatile private var closed = false
    private var lastPlayedAtMs = 0L

    fun close() {
        closed = true
        val toRelease = synchronized(guard) {
            loadedCues.clear()
            readyIds.clear()
            pendingPlays.clear()
            pool.also { pool = null }
        }
        runCatching { toRelease?.release() }
        worker.shutdownNow()
    }

    fun maybePlay(
        modeWire: String?,
        volumeWire: String?,
        quietHoursEnabled: Boolean,
        cueWire: String? = null,
        preview: Boolean = false,
    ): Boolean {
        if (closed) return false
        val mode = NotifyChimeMode.parse(modeWire)
        val volume = NotifyChimeVolume.parse(volumeWire)
        val cue = NotifyChimePolicy.normalizeCue(cueWire)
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
        return try {
            worker.execute { playCue(cue, volume.gain) }
            true
        } catch (_: Exception) {
            false
        }
    }

    private fun ensurePoolLocked(): SoundPool? {
        if (closed) return null
        pool?.let { return it }
        val attrs = AudioAttributes.Builder()
            .setUsage(AudioAttributes.USAGE_NOTIFICATION)
            .setContentType(AudioAttributes.CONTENT_TYPE_SONIFICATION)
            .build()
        return SoundPool.Builder()
            .setMaxStreams(2)
            .setAudioAttributes(attrs)
            .build()
            .also { sp ->
                sp.setOnLoadCompleteListener { player, sampleId, status ->
                    val req = synchronized(guard) {
                        if (status == 0) readyIds.add(sampleId)
                        pendingPlays.remove(sampleId)
                    }
                    if (status == 0 && req != null && !closed &&
                        SystemClock.elapsedRealtime() - req.atMs <= LATE_MS
                    ) {
                        runCatching { player.play(sampleId, req.gain, req.gain, 1, 0, 1f) }
                    }
                }
                pool = sp
            }
    }

    private fun playCue(cue: String, gain: Float) {
        if (closed) return
        val fast = synchronized(guard) {
            val sp = ensurePoolLocked() ?: return
            val existing = loadedCues[cue]
            if (existing != null) {
                if (existing in readyIds) {
                    sp to existing
                } else {
                    pendingPlays[existing] = PendingPlay(gain, SystemClock.elapsedRealtime())
                    return
                }
            } else {
                null
            }
        }
        if (fast != null) {
            runCatching { fast.first.play(fast.second, gain, gain, 1, 0, 1f) }
            return
        }

        val file = extractCue(cue) ?: return
        val playNow = synchronized(guard) {
            val sp = ensurePoolLocked() ?: return
            val existing = loadedCues[cue]
            if (existing != null) {
                if (existing in readyIds) {
                    sp to existing
                } else {
                    pendingPlays[existing] = PendingPlay(gain, SystemClock.elapsedRealtime())
                    null
                }
            } else {
                val id = sp.load(file.absolutePath, 1)
                if (id == 0) return
                loadedCues[cue] = id
                if (id in readyIds) {
                    sp to id
                } else {
                    pendingPlays[id] = PendingPlay(gain, SystemClock.elapsedRealtime())
                    null
                }
            }
        }
        if (playNow != null) {
            runCatching { playNow.first.play(playNow.second, gain, gain, 1, 0, 1f) }
        }
    }

    private fun extractCue(cue: String): File? = runCatching {
        val dir = File(app.cacheDir, "chime").apply { mkdirs() }
        val target = File(dir, "$cue.wav")
        if (target.isFile && target.length() > 44L) return@runCatching target
        val part = File(dir, "$cue.wav.part")
        app.assets.open("flutter_assets/assets/sounds/$cue.wav").use { input ->
            part.outputStream().use { output -> input.copyTo(output) }
        }
        if (!part.renameTo(target)) {
            part.copyTo(target, overwrite = true)
            part.delete()
        }
        target.takeIf { it.isFile && it.length() > 44L }
    }.getOrNull()

    companion object {
        private const val LATE_MS = 1_500L
    }
}
