package io.github.ccch1mneyyy.dsh_app.companion

import android.content.Context
import android.media.AudioAttributes
import android.media.AudioFocusRequest
import android.media.AudioManager
import android.os.Bundle
import android.os.Handler
import android.os.Looper
import android.speech.tts.TextToSpeech
import android.speech.tts.UtteranceProgressListener
import io.flutter.embedding.engine.plugins.FlutterPlugin
import io.flutter.plugin.common.MethodCall
import io.flutter.plugin.common.MethodChannel
import io.github.ccch1mneyyy.dsh_app.nativemedia.ClipPlayer
import java.io.File
import java.util.Locale

/**
 * Her voice in 伙伴小屋: the phone's own text-to-speech, MethodChannel `dsh/companion_voice`
 * (lib/companion/companion_voice.dart). The app keeps no audio; the system's engine does what it
 * does with the text.
 *
 * `ready` initializes the engine (retrying a failed init on a later call) and answers whether it
 * can speak the language asked for.
 * `speak` queues one sentence under an id (or replaces everything with `flush`); `play` plays one
 * sentence of an external voice from a file the app fetched (lib/companion/companion_voice_source.dart);
 * `stop` drops what is speaking, playing and queued. Progress comes back on the same channel as `event` calls: `start`,
 * `range` (Android 8+: the characters being spoken now, for her mouth), `done`, `stopped`, `error`.
 *
 * Audio focus for the phone's voice: transient, others duck, held while lines are queued or speaking
 * and a moment after (she often talks while operating another app). Losing it ends what she is
 * saying. A refused request still speaks, as before: focus is for the others, not a gate on her voice.
 */
class CompanionVoicePlugin : FlutterPlugin, MethodChannel.MethodCallHandler {
    private lateinit var methods: MethodChannel
    private lateinit var context: Context
    private val main = Handler(Looper.getMainLooper())
    private val tts = CompanionTts({ AndroidEngine(it) }) { type, id -> emit(type, id) }

    private val audio by lazy { context.getSystemService(AudioManager::class.java) }
    private var focus: AudioFocusRequest? = null

    override fun onAttachedToEngine(binding: FlutterPlugin.FlutterPluginBinding) {
        context = binding.applicationContext
        methods = MethodChannel(binding.binaryMessenger, CHANNEL).also { it.setMethodCallHandler(this) }
    }

    override fun onDetachedFromEngine(binding: FlutterPlugin.FlutterPluginBinding) {
        methods.setMethodCallHandler(null)
        tts.detach()
        playing = null
        player?.release()
        player = null
    }

    override fun onMethodCall(call: MethodCall, result: MethodChannel.Result) {
        when (call.method) {
            "ready" -> tts.ready(call.argument<String>("language") ?: "zh-CN", reply(call, result))
            "speak" -> {
                val line = CompanionTts.Line(
                    id = call.argument<String>("id") ?: return result.success(false),
                    text = call.argument<String>("text") ?: return result.success(false),
                    flush = call.argument<Boolean>("flush") == true,
                    rate = (call.argument<Double>("rate") ?: 1.0).toFloat(),
                    pitch = (call.argument<Double>("pitch") ?: 1.0).toFloat(),
                )
                tts.speak(line, reply(call, result))
            }
            "play" -> result.success(play(call))
            "stop" -> {
                tts.stop()
                playing = null
                player?.release()
                result.success(null)
            }
            else -> result.notImplemented()
        }
    }

    // Older clients expect a boolean, including on failure.
    private fun reply(call: MethodCall, result: MethodChannel.Result): (TtsFailure?) -> Unit = { failure ->
        if (failure != null && call.argument<Boolean>("reportFailure") == true) {
            result.error(failure.code, null, null)
        } else {
            result.success(failure == null)
        }
    }

    private inner class AndroidEngine(initialized: (Boolean) -> Unit) : CompanionTts.Engine {
        // A service killed during binding may never call onInit.
        private val timeout = Runnable { initialized(false) }
        private val engine = TextToSpeech(context) { code ->
            main.post {
                main.removeCallbacks(timeout)
                initialized(code == TextToSpeech.SUCCESS)
            }
        }

        init {
            engine.setOnUtteranceProgressListener(progress)
            engine.setAudioAttributes(SPEECH)
            main.postDelayed(timeout, 10_000)
        }

        override fun select(language: String): Boolean {
            val locale = Locale.forLanguageTag(language)
            return engine.isLanguageAvailable(locale) >= TextToSpeech.LANG_AVAILABLE &&
                engine.setLanguage(locale) >= TextToSpeech.LANG_AVAILABLE
        }

        override fun confirmsMissing(language: String): Boolean {
            // A null/empty catalog doesn't prove that the service is reachable.
            val voices = engine.voices ?: return false
            val code = Locale.forLanguageTag(language).language
            return voices.isNotEmpty() && voices.none {
                it.locale.language == code && TextToSpeech.Engine.KEY_FEATURE_NOT_INSTALLED !in it.features
            }
        }

        override fun speak(line: CompanionTts.Line, receipt: String): Boolean {
            engine.setSpeechRate(line.rate)
            engine.setPitch(line.pitch)
            val queue = if (line.flush) TextToSpeech.QUEUE_FLUSH else TextToSpeech.QUEUE_ADD
            requestFocus()
            return engine.speak(line.text, queue, Bundle(), receipt) == TextToSpeech.SUCCESS
        }

        override fun stop() {
            runCatching { engine.stop() }
            abandonFocus()
        }

        override fun shutdown() {
            main.removeCallbacks(timeout)
            stop()
            runCatching { engine.shutdown() }
        }
    }

    private fun heard(type: String, receipt: String?, start: Int? = null, end: Int? = null) {
        main.post {
            val terminal = type != "start" && type != "range"
            val id = tts.progress(receipt, terminal) ?: return@post
            emit(type, id, start, end)
            if (terminal && tts.idle) {
                // Her next line often follows within a moment: others don't bob back up in between.
                main.removeCallbacks(release)
                main.postDelayed(release, 1_000)
            }
        }
    }

    private val release = Runnable { if (tts.idle) abandonFocus() }

    private fun requestFocus() {
        if (focus != null) return
        val am = audio ?: return
        lateinit var request: AudioFocusRequest
        request = AudioFocusRequest.Builder(AudioManager.AUDIOFOCUS_GAIN_TRANSIENT_MAY_DUCK)
            .setAudioAttributes(SPEECH)
            .setOnAudioFocusChangeListener { change ->
                if (change == AudioManager.AUDIOFOCUS_LOSS || change == AudioManager.AUDIOFOCUS_LOSS_TRANSIENT) {
                    // A late event for an already-abandoned request leaves a newer line alone.
                    main.post {
                        if (focus === request) tts.stop()
                    }
                }
            }
            .build()
        // Refused: she speaks anyway, and her next line asks again. The refused request is still
        // registered with the system, so it is abandoned now rather than left to pile up.
        if (am.requestAudioFocus(request) == AudioManager.AUDIOFOCUS_REQUEST_GRANTED) focus = request
        else runCatching { am.abandonAudioFocusRequest(request) }
    }

    private fun abandonFocus() {
        main.removeCallbacks(release)
        val request = focus ?: return
        focus = null
        runCatching { audio?.abandonAudioFocusRequest(request) }
    }

    // An external voice's sentence, as an audio file the app fetched: one at a time, through the
    // same player as plugin clips (audio focus, interruptions, late callbacks all handled there).
    private var player: ClipPlayer? = null
    private var playing: String? = null

    private fun play(call: MethodCall): Boolean {
        val id = call.argument<String>("id") ?: return false
        val path = call.argument<String>("path") ?: return false
        val file = File(path)
        if (!file.isFile) return false
        val clips = player ?: ClipPlayer(
            context,
            object : ClipPlayer.Listener {
                override fun onStarted() = send("start", playing)

                override fun onEnded() = send("done", playing.also { playing = null })

                override fun onStopped(reason: String) = send("stopped", playing.also { playing = null })

                override fun onError(reason: String) = send("error", playing.also { playing = null })
            },
        ).also { player = it }
        // The one before ends here; nothing more comes from it.
        playing?.let { send("stopped", it) }
        playing = id
        return clips.play(file).also { if (!it) playing = null }
    }

    private fun send(type: String, id: String?) {
        main.post { emit(type, id) }
    }

    private fun emit(type: String, id: String?, start: Int? = null, end: Int? = null) {
        methods.invokeMethod("event", mapOf("type" to type, "id" to id, "start" to start, "end" to end))
    }

    private val progress =
        object : UtteranceProgressListener() {
            override fun onStart(utteranceId: String?) = heard("start", utteranceId)

            override fun onDone(utteranceId: String?) = heard("done", utteranceId)

            override fun onStop(utteranceId: String?, interrupted: Boolean) = heard("stopped", utteranceId)

            @Deprecated("Deprecated in Java")
            override fun onError(utteranceId: String?) = heard("error", utteranceId)

            override fun onError(utteranceId: String?, errorCode: Int) = heard("error", utteranceId)

            override fun onRangeStart(utteranceId: String?, start: Int, end: Int, frame: Int) =
                heard("range", utteranceId, start, end)
        }

    companion object {
        private const val CHANNEL = "dsh/companion_voice"

        /** The same as an external voice's sentences (ClipPlayer): speech on the media volume. */
        private val SPEECH: AudioAttributes = AudioAttributes.Builder()
            .setUsage(AudioAttributes.USAGE_MEDIA)
            .setContentType(AudioAttributes.CONTENT_TYPE_SPEECH)
            .build()
    }
}
