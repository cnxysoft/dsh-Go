package io.github.ccch1mneyyy.dsh_app.phone

import java.util.UUID

/** The logical interruption record only. No payload, replay or physical-resource receipts.
 * Its storage lock never calls Tasks, the registry, listeners or UI. status() is memory-only.
 * Optional [readDetails]/[commitDetails] store best-effort human-readable inspection labels
 * in a separate sidecar so the core `records` schema stays unchanged and fault-isolated. */
class PhoneTaskJournal(
    private val read: () -> String?,
    private val commit: (String) -> Boolean,
    private val processInstance: String = PROCESS_INSTANCE,
    private val clock: () -> Long = System::currentTimeMillis,
    private val readDetails: () -> String? = { null },
    private val commitDetails: (String) -> Unit = {},
) {
    class Record internal constructor(val token: String, val process: String,
        val taskId: Long, val lifecycle: Long, val startedAt: Long)
    data class Detail(val tool: String? = null, val summary: String? = null, val sessionId: String? = null)
    data class PendingItem(val startedAt: Long, val tool: String?, val summary: String?, val sessionId: String?)
    data class PendingBatch(val batchToken: String, val count: Int, val items: List<PendingItem>)

    private val lock = Any()
    private var loaded = false
    private var attempted = false
    private var records = emptyList<Record>()
    private val details = linkedMapOf<String, Detail>()
    private val failedClears = mutableSetOf<String>()
    private var batch = emptySet<String>()
    private var batchToken: String? = null
    private var corruptToken: String? = null
    private var error: String? = null
    @Volatile private var pending: PendingBatch? = null
    @Volatile private var summary: Map<String, Any?> = mapOf(
        "version" to 1, "state" to "loading", "count" to 0, "batchToken" to null, "error" to null)

    fun status(): Map<String, Any?> = summary
    fun pendingBatch(): PendingBatch? = pending
    fun record(owner: PhoneTasks.Owner) = Record(UUID.randomUUID().toString(), processInstance,
        owner.taskId, owner.lifecycle, clock())

    fun load(): Boolean = synchronized(lock) { loadLocked() }
    private fun loadLocked(): Boolean {
        if (loaded) return true
        if (attempted) return false
        attempted = true
        val raw = try { read() } catch (_: Exception) { error = "loadFailed"; publish(); return false }
        return try {
            records = if (raw == null) emptyList() else decode(raw)
            loadDetailsLocked()
            loaded = true
            error = null
            publish()
            true
        } catch (_: Exception) {
            corruptToken = UUID.randomUUID().toString()
            error = null
            publish()
            false
        }
    }

    /** Runs on the bridge call thread, before Begin/prepare and outside all task locks. */
    fun refusal(): String? = synchronized(lock) {
        if (!loadLocked() || error != null) STORAGE_MESSAGE
        else if (batch.isNotEmpty()) INTERRUPTION_MESSAGE else null
    }

    fun mark(record: Record, detail: Detail? = null): Boolean = synchronized(lock) {
        if (!loadLocked() || error != null || batch.isNotEmpty()) return false
        val clean = detail?.let(::sanitize)
        if (records.any { it.token == record.token }) {
            if (clean != null && details[record.token] != clean) {
                details[record.token] = clean
                persistDetailsLocked()
            }
            return true
        }
        if (records.size >= 256) { error = "writeFailed"; publish(); return false }
        val ok = write(records + record)
        if (ok && clean != null) {
            details[record.token] = clean
            persistDetailsLocked()
        }
        ok
    }

    /** Updates human-readable inspection label for an already-marked scope without rewriting `records`. */
    fun updateDetail(record: Record, detail: Detail) = synchronized(lock) {
        if (!loaded || records.none { it.token == record.token }) return@synchronized
        val clean = sanitize(detail)
        if (details[record.token] == clean) return@synchronized
        details[record.token] = clean
        persistDetailsLocked()
    }

    /** Caller has proved this exact scope's body and strict cleanup finished. Even an unconfirmed
     * mark is removed with a real commit: a failed prior write is not evidence of absence. */
    fun clear(record: Record): Boolean = synchronized(lock) {
        if (!loadLocked()) return false
        val ok = write(records.filterNot { it.token == record.token })
        if (ok) {
            failedClears.remove(record.token)
            if (details.remove(record.token) != null) persistDetailsLocked()
        } else failedClears.add(record.token)
        error = if (ok && failedClears.isEmpty()) null else "writeFailed"
        publish()
        ok
    }

    fun acknowledge(token: String): Boolean = synchronized(lock) {
        if (token == corruptToken) {
            val ok = persist(emptyList())
            if (ok) {
                loaded = true; corruptToken = null
                details.clear(); persistDetailsLocked()
            }
            error = if (ok) null else "writeFailed"
            publish()
            return ok
        }
        if (!loaded || error != null || token != batchToken || batch.isEmpty()) return false
        val removed = batch
        val ok = write(records.filterNot { it.process != processInstance && it.token in removed })
        if (ok && details.keys.removeAll(removed)) persistDetailsLocked()
        ok
    }

    /** Retry an actual read or persist the last known snapshot after a failed transaction.
     * Failed ACK is not replayed; the original visible batch still needs its user's ACK. */
    fun retryStorage(): Boolean = synchronized(lock) {
        if (corruptToken != null) return false
        if (!loaded) { attempted = false; return loadLocked() }
        if (error == null) true else write(records)
    }

    private fun persist(next: List<Record>): Boolean = try {
        commit(Json.write(mapOf("version" to 1, "records" to next.map { r -> mapOf(
            "token" to r.token, "processInstance" to r.process, "taskId" to r.taskId,
            "lifecycle" to r.lifecycle, "startedAt" to r.startedAt) })))
    } catch (_: Exception) { false }

    private fun write(next: List<Record>): Boolean {
        val ok = persist(next)
        if (ok) { records = next; error = if (failedClears.isEmpty()) null else "writeFailed" } else error = "writeFailed"
        publish()
        return ok
    }

    private fun loadDetailsLocked() {
        details.clear()
        val raw = runCatching { readDetails() }.getOrNull() ?: return
        val parsed = runCatching { Json.parse(raw) as? Map<*, *> }.getOrNull() ?: return
        val liveTokens = records.mapTo(HashSet()) { it.token }
        for ((k, v) in parsed) {
            val token = k as? String ?: continue
            if (token !in liveTokens) continue
            val m = v as? Map<*, *> ?: continue
            details[token] = sanitize(Detail(
                tool = m["tool"] as? String,
                summary = m["summary"] as? String,
                sessionId = m["sessionId"] as? String,
            ))
        }
    }

    private fun persistDetailsLocked() {
        val liveTokens = records.mapTo(HashSet()) { it.token }
        details.keys.retainAll(liveTokens)
        val encoded = details.entries.associate { (token, d) ->
            token to buildMap<String, Any?> {
                d.tool?.let { put("tool", it) }
                d.summary?.let { put("summary", it) }
                d.sessionId?.let { put("sessionId", it) }
            }
        }
        runCatching { commitDetails(Json.write(encoded)) }
    }

    private fun sanitize(detail: Detail): Detail = Detail(
        tool = cleanText(detail.tool, 64),
        summary = cleanText(detail.summary, 160),
        sessionId = cleanText(detail.sessionId, 128),
    )

    private fun cleanText(value: String?, max: Int): String? {
        if (value == null) return null
        val oneLine = value.replace(Regex("[\\r\\n\\t]+"), " ").replace(Regex(" {2,}"), " ").trim()
        if (oneLine.isEmpty()) return null
        return if (oneLine.length <= max) oneLine else oneLine.take(max - 1).trimEnd() + "…"
    }

    private fun publish() {
        val oldRecords = records.filter { it.process != processInstance }
        val old = oldRecords.map { it.token }.toSet()
        if (old != batch) { batch = old; batchToken = if (old.isEmpty()) null else UUID.randomUUID().toString() }
        val state = when {
            corruptToken != null -> "corrupt"
            error != null -> "error"
            loaded -> "ready"
            else -> "loading"
        }
        val items = oldRecords.sortedByDescending { it.startedAt }.take(MAX_VISIBLE_DETAILS).map { r ->
            val d = details[r.token]
            PendingItem(r.startedAt, d?.tool, d?.summary, d?.sessionId)
        }
        val activeToken = batchToken.takeIf { state == "ready" }
        pending = if (activeToken != null && batch.isNotEmpty()) PendingBatch(activeToken, batch.size, items) else null
        summary = buildMap {
            put("version", 1)
            put("state", state)
            put("count", batch.size)
            put("batchToken", corruptToken ?: activeToken)
            put("error", error)
            if (items.isNotEmpty()) {
                put("details", items.map { item ->
                    mapOf(
                        "startedAt" to item.startedAt,
                        "tool" to item.tool,
                        "summary" to item.summary,
                        "sessionId" to item.sessionId,
                    )
                })
            }
        }
    }

    private fun decode(raw: String): List<Record> {
        val root = Json.parse(raw) as? Map<*, *> ?: error("format")
        require(root.keys == setOf("version", "records") && root["version"] == 1L)
        val list = root["records"] as? List<*> ?: error("records")
        require(list.size <= 256)
        val decoded = list.map { item ->
            val m = item as? Map<*, *> ?: error("record")
            require(m.keys == setOf("token", "processInstance", "taskId", "lifecycle", "startedAt"))
            fun uuid(key: String): String = (m[key] as? String)?.takeIf {
                runCatching { UUID.fromString(it).toString() == it }.getOrDefault(false)
            } ?: error("uuid")
            fun number(key: String): Long = (m[key] as? Long)?.takeIf { it >= 0 } ?: error("number")
            Record(uuid("token"), uuid("processInstance"), number("taskId"), number("lifecycle"), number("startedAt"))
        }
        require(decoded.map { it.token }.distinct().size == decoded.size)
        return decoded
    }

    companion object {
        private val PROCESS_INSTANCE = UUID.randomUUID().toString()
        private const val MAX_VISIBLE_DETAILS = 10
        private val SHELL_WRAPPERS = setOf("env", "command", "builtin", "exec", "time", "nohup", "setsid")
        private val ENV_ASSIGNMENT = Regex("^[A-Za-z_][A-Za-z0-9_]*=.*")
        // l10n:keep agent interruption result
        const val INTERRUPTION_MESSAGE = "上次手机任务中断或未能保存结束状态，操作结果可能已经发生。本次未执行。请先在手机操控页核对中断提示。"
        // l10n:keep agent storage result
        const val STORAGE_MESSAGE = "无法保存或读取任务状态，本次未执行。请在手机操控页重试保存或读取。"

        /**
         * Produce a privacy-safe, human-readable inspection label for sidecar display/prompts.
         * Never persists typed text, raw shell arguments/env values, or URL userinfo/path/query/fragment.
         */
        internal fun safeSummary(tool: String, args: Map<String, Any?>): String? = when (tool) {
            PhoneToolCatalog.ANDROID_SHELL -> shellExecutableLabel(args["command"] as? String)
            PhoneToolCatalog.OPEN -> (args["app"] as? String)?.trim()?.takeIf { it.isNotEmpty() }?.take(48)
                ?: safeUrlOrigin(args["url"] as? String)
            PhoneToolCatalog.INTENT -> (args["kind"] as? String)?.trim()?.takeIf { it.isNotEmpty() }?.take(48)
            PhoneToolCatalog.TAP -> (args["text"] as? String)?.trim()?.takeIf { it.isNotEmpty() }?.take(48)
            PhoneToolCatalog.SCROLL -> (args["direction"] as? String)?.trim()?.takeIf { it.isNotEmpty() }?.take(32)
            PhoneToolCatalog.KEY -> (args["key"] as? String)?.trim()?.takeIf { it.isNotEmpty() }?.take(32)
            PhoneToolCatalog.RUN -> (args["skill"] as? String)?.trim()?.takeIf { it.isNotEmpty() }?.take(48)
            PhoneToolCatalog.TYPE -> null
            else -> null
        }

        internal fun shellExecutableLabel(command: String?): String? {
            if (command.isNullOrBlank()) return null
            val firstLine = command.lineSequence()
                .map { it.trim() }
                .firstOrNull { it.isNotEmpty() && !it.startsWith("#") }
                ?: return null
            for (raw in firstLine.split(Regex("\\s+"))) {
                val token = raw.trim('"', '\'', '(', ';')
                if (token.isEmpty()) continue
                if (token in SHELL_WRAPPERS) continue
                if (ENV_ASSIGNMENT.matches(token)) continue
                val base = token.substringAfterLast('/')
                val safe = base.takeWhile { it.isLetterOrDigit() || it in "._-+" }
                return safe.takeIf { it.isNotEmpty() }?.take(32)
            }
            return null
        }

        internal fun safeUrlOrigin(raw: String?): String? {
            val text = raw?.trim()?.takeIf { it.isNotEmpty() } ?: return null
            val uri = runCatching { java.net.URI(text) }.getOrNull() ?: return null
            val scheme = uri.scheme?.lowercase()?.takeIf { s ->
                s.isNotEmpty() && s.all { it.isLetterOrDigit() || it in "+.-" }
            } ?: return null
            val host = uri.host?.takeIf { it.isNotEmpty() }
            return if (host != null) "$scheme://$host".take(64) else "$scheme:"
        }
    }
}
