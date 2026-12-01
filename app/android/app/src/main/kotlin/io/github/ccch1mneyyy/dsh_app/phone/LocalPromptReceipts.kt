package io.github.ccch1mneyyy.dsh_app.phone

/** An in-memory receipt from the local composer, not proof that a shell command is authorized. */
internal class LocalPromptReceipts(
    private val ttlMs: Long = DEFAULT_UNBOUND_TTL_MS,
    private val clockMs: () -> Long = { System.nanoTime() / 1_000_000L },
) {
    private data class Key(val session: String, val prompt: String)
    private data class Entry(var run: String?, val createdAtMs: Long)
    private val recent = LinkedHashMap<Key, Entry>() // run is null until a run first presents the receipt

    private fun pruneExpired(nowMs: Long) {
        if (ttlMs <= 0L) return
        recent.entries.removeAll { (_, entry) -> entry.run == null && nowMs - entry.createdAtMs > ttlMs }
    }

    @Synchronized fun remember(session: String, prompt: String) {
        val nowMs = clockMs()
        pruneExpired(nowMs)
        val key = Key(session, prompt)
        if (key in recent) return // An idempotent send must not unbind an existing run.
        if (recent.size == 128) recent.remove(recent.keys.first())
        recent[key] = Entry(run = null, createdAtMs = nowMs)
    }

    @Synchronized fun matches(session: String, prompt: String, run: String): Boolean {
        val nowMs = clockMs()
        pruneExpired(nowMs)
        val key = Key(session, prompt)
        val entry = recent[key] ?: return false
        val bound = entry.run
        if (bound != null) return bound == run
        entry.run = run
        return true
    }

    @Synchronized fun end(session: String, run: String) {
        recent.entries.removeAll { it.key.session == session && it.value.run == run }
    }

    @Synchronized fun clear() = recent.clear()

    companion object {
        const val DEFAULT_UNBOUND_TTL_MS = 5 * 60_000L
    }
}
