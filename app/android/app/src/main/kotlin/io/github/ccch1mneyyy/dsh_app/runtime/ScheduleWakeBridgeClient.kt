package io.github.ccch1mneyyy.dsh_app.runtime

import org.json.JSONObject
import java.io.IOException
import java.net.HttpURLConnection
import java.net.URL
import java.net.URLEncoder

internal data class ScheduleWakeSnapshot(
    val supported: Boolean,
    val busy: Boolean,
    val activeTurns: Int,
    val activeSchedules: Int,
    val nextWakeAtMs: Long?,
    val scheduleRevision: Long,
)

/**
 * Lightweight loopback HTTP client for `dsh-go-bridge`'s `/dsh-go/v1/schedule/wake` endpoint.
 * Authenticates via `GET /?token=<launchToken>` to obtain the signed session cookie, caching it
 * per `(baseUrl, token)` pair and refreshing automatically on 401. Never logs tokens or cookies.
 */
internal class ScheduleWakeBridgeClient {
    private var cachedKey: Pair<String, String>? = null
    private var cachedCookie: String? = null

    @Synchronized
    fun reset() {
        cachedKey = null
        cachedCookie = null
    }

    /**
     * Queries (or drives when [drive] is true) the local bridge.
     * Returns null when the local server is unreachable or does not implement the route.
     */
    fun query(baseUrl: String, token: String, drive: Boolean): ScheduleWakeSnapshot? {
        val normalizedBase = baseUrl.trimEnd('/')
        val cookie = obtainCookie(normalizedBase, token, forceRefresh = false) ?: return null
        val first = exchange(normalizedBase, cookie, drive)
        if (first.status == 401 || first.status == 403) {
            val refreshed = obtainCookie(normalizedBase, token, forceRefresh = true) ?: return null
            val retry = exchange(normalizedBase, refreshed, drive)
            return if (retry.status == 200) parseSnapshot(retry.body) else null
        }
        return if (first.status == 200) parseSnapshot(first.body) else null
    }

    @Synchronized
    private fun obtainCookie(baseUrl: String, token: String, forceRefresh: Boolean): String? {
        val key = baseUrl to token
        if (!forceRefresh && cachedKey == key && cachedCookie != null) return cachedCookie
        val encoded = URLEncoder.encode(token, "UTF-8")
        val conn = (URL("$baseUrl/?token=$encoded").openConnection() as HttpURLConnection).apply {
            requestMethod = "GET"
            instanceFollowRedirects = false
            connectTimeout = 2_000
            readTimeout = 3_000
            useCaches = false
        }
        return try {
            conn.connect()
            val cookies = conn.headerFields
                .filterKeys { it != null && it.equals("Set-Cookie", ignoreCase = true) }
                .values
                .flatten()
            val auth = cookies
                .map { it.substringBefore(';').trim() }
                .firstOrNull { it.startsWith("dsh-auth-") && it.contains('=') }
            if (auth != null) {
                cachedKey = key
                cachedCookie = auth
            }
            auth
        } catch (_: IOException) {
            null
        } finally {
            conn.disconnect()
        }
    }

    private data class Exchange(val status: Int, val body: String)

    private fun exchange(baseUrl: String, cookie: String, drive: Boolean): Exchange {
        val conn = (URL("$baseUrl/dsh-go/v1/schedule/wake").openConnection() as HttpURLConnection).apply {
            requestMethod = if (drive) "POST" else "GET"
            instanceFollowRedirects = false
            connectTimeout = 2_000
            readTimeout = if (drive) 10_000 else 4_000
            useCaches = false
            setRequestProperty("Cookie", cookie)
            if (drive) {
                doOutput = true
                setRequestProperty("Content-Type", "application/json; charset=utf-8")
            }
        }
        return try {
            if (drive) {
                conn.outputStream.use { it.write("""{"drive":true}""".toByteArray(Charsets.UTF_8)) }
            }
            val status = conn.responseCode
            val stream = if (status in 200..299) conn.inputStream else conn.errorStream
            val body = stream?.bufferedReader(Charsets.UTF_8)?.use { it.readText() }.orEmpty()
            Exchange(status, body)
        } catch (_: IOException) {
            Exchange(0, "")
        } finally {
            conn.disconnect()
        }
    }

    companion object {
        internal fun parseSnapshot(body: String): ScheduleWakeSnapshot? = runCatching {
            val json = JSONObject(body)
            val nextWake = if (json.isNull("nextWakeAtMs")) null else json.optLong("nextWakeAtMs", -1L).takeIf { it > 0L }
            ScheduleWakeSnapshot(
                supported = json.optBoolean("supported", false),
                busy = json.optBoolean("busy", false),
                activeTurns = json.optInt("activeTurns", 0),
                activeSchedules = json.optInt("activeSchedules", 0),
                nextWakeAtMs = nextWake,
                scheduleRevision = json.optLong("scheduleRevision", 0L),
            )
        }.getOrNull()
    }
}
