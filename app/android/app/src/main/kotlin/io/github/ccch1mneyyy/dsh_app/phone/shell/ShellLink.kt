package io.github.ccch1mneyyy.dsh_app.phone.shell

import android.os.Bundle
import io.github.ccch1mneyyy.dsh_app.phone.background.Bundles
import io.github.muntashirakon.adb.AdbStream
import java.io.IOException
import java.io.InputStream
import java.io.OutputStream
import java.util.concurrent.Executors
import java.util.concurrent.Future
import java.util.concurrent.TimeUnit
import java.util.concurrent.TimeoutException
import java.util.concurrent.atomic.AtomicBoolean
import kotlin.concurrent.thread

internal data class ShellConnection(val link: ShellLink? = null, val errorCode: String? = null)

/** A timed-out exchange always retires the link; its response can never become a later reply. */
internal class ShellLink private constructor(
    val backend: String,
    private val exchangeMap: MapExchange,
    private val transportAlive: () -> Boolean,
    private val retire: () -> Unit,
    private val initialProbeTimeoutMs: Long,
) {
    private fun interface MapExchange {
        fun call(body: Map<String, Any?>): Map<String, Any?>
    }

    constructor(
        backend: String,
        exchange: (Bundle) -> Bundle,
        transportAlive: () -> Boolean,
        retire: () -> Unit,
        initialProbeTimeoutMs: Long = ShellProtocol.RPC_TIMEOUT_MS,
    ) : this(
        backend = backend,
        exchangeMap = MapExchange { body -> exchange(shellBundle(body)).shellMap() },
        transportAlive = transportAlive,
        retire = retire,
        initialProbeTimeoutMs = initialProbeTimeoutMs,
    )
    private val closed = AtomicBoolean(false)
    private val serial = Any()
    private val worker = Executors.newSingleThreadExecutor { task ->
        Thread(task, "dsh-shell-rpc").apply { isDaemon = true }
    }
    @Volatile var uid: Int = -1
        private set
    @Volatile private var instance: String? = null

    fun probe(timeoutMs: Long = initialProbeTimeoutMs): Boolean {
        val response = call(mapOf("op" to "probe"), timeoutMs = timeoutMs)
        val actualUid = response["uid"] as? Int ?: return false
        val peer = response["instance"] as? String ?: return false
        if (response["ok"] != true || response["revision"] != ShellProtocol.REVISION ||
            !ShellProtocol.validUid(backend, actualUid) || peer.isBlank()) return false
        uid = actualUid
        instance = peer
        return true
    }

    fun call(
        values: Map<String, Any?>,
        timeoutMs: Long = ShellProtocol.RPC_TIMEOUT_MS,
        beforeSend: () -> Boolean = { true },
    ): Map<String, Any?> = synchronized(serial) {
        if (!alive()) throw IOException("transportLost")
        val body = values + mapOf("revision" to ShellProtocol.REVISION, "instance" to instance)
        val future = worker.submit<Map<String, Any?>> {
            if (!beforeSend()) ShellProtocol.failure("cancelled") else exchangeMap.call(body)
        }
        try {
            future.get(timeoutMs.coerceAtLeast(1L), TimeUnit.MILLISECONDS)
        } catch (_: TimeoutException) {
            future.cancel(true)
            close()
            throw IOException(if (backend == "root") "rootTimeout" else "transportLost")
        } catch (_: InterruptedException) {
            future.cancel(true)
            close()
            Thread.currentThread().interrupt()
            throw IOException(if (backend == "root") "rootCancelled" else "transportLost")
        } catch (_: Exception) {
            future.cancel(true)
            close()
            throw IOException("transportLost")
        }
    }

    fun alive(): Boolean = !closed.get() && transportAlive()

    fun close() {
        if (!closed.compareAndSet(false, true)) return
        worker.shutdownNow().forEach { (it as? Future<*>)?.cancel(false) }
        Thread({ runCatching { retire() } }, "dsh-shell-retire").apply { isDaemon = true; start() }
    }

    companion object {
        fun adb(stream: AdbStream): ShellLink = pipes("adb", stream.openInputStream(), stream.openOutputStream(),
            { !stream.isClosed }, { stream.close() })

        fun pipes(backend: String, input: InputStream, output: OutputStream,
                  alive: () -> Boolean, retire: () -> Unit): ShellLink {
            var synced = false
            return ShellLink(backend, { request ->
                if (!synced) { ShellWire.sync(input); synced = true }
                ShellWire.write(output, Bundles.marshal(request))
                Bundles.unmarshal(ShellWire.read(input) ?: throw IOException("transportLost"))
            }, alive, retire)
        }

        fun root(process: Process, initialProbeTimeoutMs: Long = ShellRootBackend.INITIAL_PROBE_TIMEOUT_MS): ShellLink {
            // Drain su / root-manager stderr without exposing it or letting the pipe block.
            thread(isDaemon = true, name = "dsh-shell-root-stderr") {
                runCatching {
                    val err = process.errorStream
                    val buf = ByteArray(4096)
                    while (err.read(buf) >= 0) {
                    }
                }
            }
            val synced = AtomicBoolean(false)
            val input = process.inputStream
            val output = process.outputStream
            return ShellLink(
                backend = "root",
                exchangeMap = MapExchange { body ->
                    if (synced.compareAndSet(false, true)) ShellWire.sync(input)
                    ShellWire.write(output, Bundles.marshal(shellBundle(body)))
                    Bundles.unmarshal(ShellWire.read(input) ?: throw IOException("transportLost")).shellMap()
                },
                transportAlive = { process.isAlive },
                retire = {
                    // EOF tells AndroidShellMain to exit cleanly and tear down its owned job before su is killed.
                    runCatching { output.close() }
                    runCatching { process.waitFor(2, TimeUnit.SECONDS) }
                    if (process.isAlive) runCatching { process.destroyForcibly() }
                    runCatching { input.close() }
                    runCatching { process.errorStream.close() }
                },
                initialProbeTimeoutMs = initialProbeTimeoutMs,
            )
        }
    }
}
