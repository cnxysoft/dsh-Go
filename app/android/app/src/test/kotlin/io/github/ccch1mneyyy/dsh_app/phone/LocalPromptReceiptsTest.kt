package io.github.ccch1mneyyy.dsh_app.phone

import org.junit.Assert.*
import org.junit.Test

class LocalPromptReceiptsTest {
    @Test fun bindsOnlyTheSameSessionAndFirstRun() {
        val r = LocalPromptReceipts()
        r.remember("A", "p")
        assertFalse(r.matches("B", "p", "run"))
        assertFalse(r.matches("A", "other", "run"))
        assertTrue(r.matches("A", "p", "run"))
        r.remember("A", "p")
        assertFalse(r.matches("A", "p", "next"))
        r.end("B", "run")
        assertTrue(r.matches("A", "p", "run"))
        r.end("A", "run")
        assertFalse(r.matches("A", "p", "run"))
    }

    @Test fun boundedMemoryAndBridgeResetLoseReceiptsInsteadOfExtendingThem() {
        val r = LocalPromptReceipts()
        repeat(129) { r.remember("A", "p$it") }
        assertFalse(r.matches("A", "p0", "first"))
        assertTrue(r.matches("A", "p1", "next"))
        r.clear()
        assertFalse(r.matches("A", "p1", "next"))
        assertFalse(r.matches("A", "p128", "next"))
    }

    @Test fun unboundReceiptsExpireAfterTtlWhileBoundReceiptsStayValidForTheirRun() {
        var now = 1_000L
        val r = LocalPromptReceipts(ttlMs = 60_000L, clockMs = { now })
        r.remember("A", "p-stale")
        r.remember("A", "p-bound")
        assertTrue(r.matches("A", "p-bound", "run1"))

        now += 61_000L
        assertFalse(r.matches("A", "p-stale", "run2"))
        assertTrue(r.matches("A", "p-bound", "run1"))
        assertFalse(r.matches("A", "p-bound", "run2"))
    }
}
