package io.github.ccch1mneyyy.dsh_app.companion

internal enum class TtsFailure(val code: String) {
    SERVICE("tts-service-unavailable"),
    LANGUAGE("tts-language-unavailable"),
    CANCELLED("cancelled"),
}

/** All calls, including init and progress, are serialized on the platform thread. */
internal class CompanionTts(
    private val open: ((Boolean) -> Unit) -> Engine,
    private val interrupted: (type: String, id: String) -> Unit,
) {
    interface Engine {
        fun select(language: String): Boolean
        fun confirmsMissing(language: String): Boolean
        fun speak(line: Line, receipt: String): Boolean
        fun stop()
        fun shutdown()
    }

    data class Line(val id: String, val text: String, val flush: Boolean, val rate: Float, val pitch: Float)

    private data class Request(val language: String, val line: Line?, val reply: (TtsFailure?) -> Unit)

    private var engine: Engine? = null
    private var starting = false
    private var language = "zh-CN"
    private var selected: String? = null
    private val waiting = mutableListOf<Request>()
    private val speaking = mutableMapOf<String, String>()
    private var serial = 0L
    val idle get() = speaking.isEmpty()

    fun ready(language: String, reply: (TtsFailure?) -> Unit) {
        this.language = language
        submit(Request(language, null, reply))
    }

    fun speak(line: Line, reply: (TtsFailure?) -> Unit) {
        if (line.flush) {
            cancelLines()
            interrupt("stopped")
        }
        submit(Request(language, line, reply))
    }

    private fun submit(request: Request) {
        if (engine != null && !starting) admit(request, retry = true) else bind(request)
    }

    private fun bind(request: Request) {
        waiting += request
        if (starting) return
        starting = true
        // The Android adapter posts init, even if the constructor calls back inline.
        var fresh: Engine? = null
        try {
            fresh = open { ok ->
                if (engine === fresh && starting) initialized(ok)
            }
            engine = fresh
        } catch (_: RuntimeException) {
            initialized(false)
        }
    }

    private fun initialized(ok: Boolean) {
        starting = false
        val batch = waiting.toList()
        waiting.clear()
        if (!ok) retire()
        // A new binding is the single recovery attempt. Never resubmit this batch.
        for (request in batch) admit(request, retry = false)
    }

    private fun admit(request: Request, retry: Boolean) {
        val current = engine ?: return request.reply(TtsFailure.SERVICE)
        val line = request.line
        var failure: TtsFailure? = null
        if (line == null || selected != request.language) {
            // Android also returns a negative language code when no longer bound.
            failure = try {
                when {
                    current.select(request.language) -> null
                    current.confirmsMissing(request.language) -> TtsFailure.LANGUAGE
                    else -> TtsFailure.SERVICE
                }
            } catch (_: RuntimeException) {
                TtsFailure.SERVICE
            }
            selected = if (failure == null) request.language else null
        }
        if (failure == null && line != null) {
            val receipt = (++serial).toString()
            val accepted = try {
                current.speak(line, receipt)
            } catch (_: RuntimeException) {
                // Admission is uncertain: only an explicit refusal may be replayed.
                retire()
                return request.reply(TtsFailure.SERVICE)
            }
            if (accepted) speaking[receipt] = line.id else failure = TtsFailure.SERVICE
        }
        if (failure == TtsFailure.SERVICE) {
            retire()
            if (retry) return bind(request)
        }
        request.reply(failure)
    }

    // Native receipts never repeat, even when Dart reuses an id after stop or rebind.
    fun progress(receipt: String?, terminal: Boolean): String? =
        if (terminal) speaking.remove(receipt) else speaking[receipt]

    fun stop() {
        cancelLines()
        if (!starting) engine?.stop()
        interrupt("stopped")
    }

    private fun cancelLines() {
        val cancelled = waiting.filter { it.line != null }
        waiting.removeAll { it.line != null }
        for (request in cancelled) request.reply(TtsFailure.CANCELLED)
    }

    private fun interrupt(type: String) {
        for (id in speaking.values) interrupted(type, id)
        speaking.clear()
    }

    private fun retire() {
        val old = engine
        engine = null
        selected = null
        old?.shutdown()
        interrupt("error")
    }

    fun detach() {
        speaking.clear()
        starting = false
        retire()
        for (request in waiting) request.reply(TtsFailure.CANCELLED)
        waiting.clear()
    }
}
