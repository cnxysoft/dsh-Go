package io.github.ccch1mneyyy.dsh_app.companion

import org.junit.Assert.assertEquals
import org.junit.Assert.assertFalse
import org.junit.Assert.assertNull
import org.junit.Assert.assertTrue
import org.junit.Test

class CompanionTtsTest {
    private class Engine(val init: (Boolean) -> Unit) : CompanionTts.Engine {
        var available = true
        var missing = false
        var accepts = true
        var throwsOnSpeak = false
        var shutdowns = 0
        var stops = 0
        val languages = mutableListOf<String>()
        val attempts = mutableListOf<Pair<CompanionTts.Line, String>>()

        override fun select(language: String): Boolean {
            languages += language
            return available
        }

        override fun confirmsMissing(language: String) = missing

        override fun speak(line: CompanionTts.Line, receipt: String): Boolean {
            attempts += line to receipt
            if (throwsOnSpeak) error("unknown admission")
            return accepts
        }

        override fun stop() { stops++ }
        override fun shutdown() { shutdowns++ }
    }

    private val engines = mutableListOf<Engine>()
    private val replies = mutableListOf<TtsFailure?>()
    private val ended = mutableListOf<Pair<String, String>>()
    private val tts = CompanionTts({ Engine(it).also(engines::add) }) { type, id -> ended += type to id }
    private val line = CompanionTts.Line("first", "你好。", false, 1.0f, 1.12f)

    private fun warm(): Engine {
        tts.ready("zh-CN") { replies += it }
        val engine = engines.single()
        engine.init(true)
        assertEquals(listOf(null), replies)
        replies.clear()
        return engine
    }

    @Test fun unboundLanguageProbeSharesOneReplacementAndIgnoresLateInit() {
        val stale = warm()
        stale.available = false
        tts.ready("zh-CN") { replies += it }
        tts.ready("en-US") { replies += it }
        assertEquals(1, stale.shutdowns)
        assertEquals(2, engines.size)
        stale.init(true)
        assertTrue(replies.isEmpty())
        val fresh = engines.last()
        fresh.init(true)
        fresh.init(false)
        assertEquals(listOf("zh-CN", "en-US"), fresh.languages)
        assertEquals(listOf(null, null), replies)
        assertEquals(0, fresh.shutdowns)
    }

    @Test fun onlyALiveEngineCanConfirmMissingLanguage() {
        val engine = warm()
        engine.available = false
        engine.missing = true
        tts.ready("zh-CN") { replies += it }
        assertEquals(listOf(TtsFailure.LANGUAGE), replies)
        assertEquals(1, engines.size)
        assertEquals(0, engine.shutdowns)
        engine.missing = false
        tts.ready("zh-CN") { replies += it }
        engines.last().apply {
            available = false
            init(true)
        }
        assertEquals(listOf(TtsFailure.LANGUAGE, TtsFailure.SERVICE), replies)
        assertEquals(2, engines.size)
        assertEquals(1, engines.last().shutdowns)
    }

    @Test fun rebindOnlyResubmitsRefusedLineAndFiltersOldAndDuplicateProgress() {
        val stale = warm()
        tts.speak(line) { replies += it }
        val previous = stale.attempts.single().second
        stale.accepts = false
        val next = line.copy(id = "next", text = "继续。")
        tts.speak(next) { replies += it }
        val refused = stale.attempts.last().second
        assertEquals(listOf("error" to line.id), ended)
        val fresh = engines.last()
        fresh.init(true)
        assertEquals(listOf("zh-CN"), fresh.languages)
        assertEquals(next, fresh.attempts.single().first)
        val receipt = fresh.attempts.single().second
        assertNull(tts.progress(previous, terminal = true))
        assertNull(tts.progress(refused, terminal = false))
        assertEquals(next.id, tts.progress(receipt, terminal = false))
        assertFalse(tts.idle)
        assertEquals(next.id, tts.progress(receipt, terminal = true))
        assertNull(tts.progress(receipt, terminal = true))
        assertTrue(tts.idle)
        assertEquals(listOf(null, null), replies)
        assertEquals(2, engines.size)
    }

    @Test fun repeatedSynchronousRefusalDoesNotLoop() {
        warm().accepts = false
        tts.speak(line) { replies += it }
        engines.last().apply {
            accepts = false
            init(true)
        }
        assertEquals(listOf(TtsFailure.SERVICE), replies)
        assertEquals(listOf(1, 1), engines.map { it.attempts.size })
        assertEquals(listOf(1, 1), engines.map { it.shutdowns })
        assertTrue(ended.isEmpty())
    }

    @Test fun uncertainAdmissionIsNeverReplayed() {
        warm().throwsOnSpeak = true
        tts.speak(line) { replies += it }
        assertEquals(listOf(TtsFailure.SERVICE), replies)
        assertEquals(1, engines.single().attempts.size)
        assertEquals(1, engines.single().shutdowns)
    }

    @Test fun stopAndFlushWhileReconnectingCannotResurrectQueuedSpeech() {
        warm().accepts = false
        tts.speak(line) { replies += it }
        tts.stop()
        tts.speak(line.copy(id = "older")) { replies += it }
        val replacement = line.copy(flush = true)
        tts.speak(replacement) { replies += it }
        val fresh = engines.last()
        fresh.init(true)
        assertEquals(listOf(TtsFailure.CANCELLED, TtsFailure.CANCELLED, null), replies)
        assertEquals(replacement, fresh.attempts.single().first)
        val receipt = fresh.attempts.single().second
        tts.stop()
        assertEquals(1, fresh.stops)
        assertEquals(listOf("stopped" to line.id), ended)
        tts.speak(line) { replies += it }
        assertNull(tts.progress(receipt, terminal = true))
        assertFalse(tts.idle)
    }

    @Test fun initFailureAndDetachDrainWaitersOnceEvenWhenInitArrivesLater() {
        warm().accepts = false
        tts.speak(line) { replies += it }
        tts.ready("zh-CN") { replies += it }
        val failed = engines.last()
        failed.init(false)
        assertEquals(listOf(TtsFailure.SERVICE, TtsFailure.SERVICE), replies)
        assertEquals(1, failed.shutdowns)
        replies.clear()
        tts.ready("zh-CN") { replies += it }
        val detached = engines.last()
        tts.detach()
        tts.ready("zh-CN") { replies += it }
        detached.init(true)
        failed.init(true)
        assertEquals(listOf(TtsFailure.CANCELLED), replies)
        assertEquals(1, detached.shutdowns)
        engines.last().init(true)
        assertEquals(listOf(TtsFailure.CANCELLED, null), replies)
    }
}
