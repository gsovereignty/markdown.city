package city.markdown.core

import kotlinx.serialization.json.Json as KJ
import kotlinx.serialization.json.JsonArray
import kotlinx.serialization.json.JsonPrimitive
import kotlinx.serialization.json.booleanOrNull
import okhttp3.HttpUrl.Companion.toHttpUrlOrNull
import okhttp3.OkHttpClient
import okhttp3.Request
import okhttp3.Response
import okhttp3.WebSocket
import okhttp3.WebSocketListener
import java.util.concurrent.CountDownLatch
import java.util.concurrent.TimeUnit
import java.util.concurrent.atomic.AtomicReference

class RelayFailure(message: String) : Exception(message)

/** Transport used by the sync engine; RelayClient is the production implementation and tests
 *  can substitute a deterministic fake. */
interface RelayTransport {
    fun publish(eventJson: String, relayUrl: String, timeoutMs: Long = 10_000): String
    fun fetch(filterJson: String, relayUrl: String, timeoutMs: Long = 20_000): List<String>
}

/** Minimal NIP-01 WebSocket client (EVENT/OK, REQ/EVENT/EOSE/CLOSE) built on OkHttp. */
class RelayClient : RelayTransport {
    private val client: OkHttpClient = OkHttpClient.Builder()
        .connectTimeout(10, TimeUnit.SECONDS)
        .writeTimeout(10, TimeUnit.SECONDS)
        .readTimeout(0, TimeUnit.MILLISECONDS)
        .pingInterval(20, TimeUnit.SECONDS)
        .build()

    override fun publish(eventJson: String, relayUrl: String, timeoutMs: Long): String {
        val url = normalizeUrl(relayUrl) ?: throw RelayFailure("invalid relay url: $relayUrl")
        val latch = CountDownLatch(1)
        val result = AtomicReference<Result<String>?>()
        val ws = client.newWebSocket(Request.Builder().url(url).build(), object : WebSocketListener() {
            override fun onOpen(webSocket: WebSocket, response: Response) {
                webSocket.send("[\"EVENT\"," + eventJson + "]")
            }

            override fun onMessage(webSocket: WebSocket, text: String) {
                val arr = parseArray(text) ?: return
                val kind = (arr.getOrNull(0) as? JsonPrimitive)?.content ?: return
                when (kind) {
                    "OK" -> {
                        val ok = (arr.getOrNull(2) as? JsonPrimitive)?.booleanOrNull == true
                        val msg = (arr.getOrNull(3) as? JsonPrimitive)?.content ?: ""
                        if (ok || msg.lowercase().startsWith("duplicate")) {
                            result.compareAndSet(null, Result.success((arr.getOrNull(1) as? JsonPrimitive)?.content ?: ""))
                        } else {
                            result.compareAndSet(null, Result.failure(RelayFailure("relay rejected event: $msg")))
                        }
                        latch.countDown()
                        webSocket.close(1000, "done")
                    }
                    "NOTICE", "CLOSED" -> {
                        val msg = arr.getOrNull(1)?.toString() ?: ""
                        result.compareAndSet(null, Result.failure(RelayFailure("relay $kind: $msg")))
                        latch.countDown()
                        webSocket.close(1000, "done")
                    }
                }
            }

            override fun onFailure(webSocket: WebSocket, t: Throwable, response: Response?) {
                val detail = if (response != null) "HTTP ${response.code}" else (t.message ?: t.javaClass.simpleName)
                result.compareAndSet(null, Result.failure(RelayFailure(detail)))
                latch.countDown()
            }

            override fun onClosed(webSocket: WebSocket, code: Int, reason: String) {
                result.compareAndSet(null, Result.failure(RelayFailure("connection closed ($code)")))
                latch.countDown()
            }
        })
        if (!latch.await(timeoutMs, TimeUnit.MILLISECONDS)) {
            ws.cancel()
            throw RelayFailure("timeout after ${timeoutMs}ms")
        }
        val r = result.get()
        if (r == null) {
            ws.cancel()
            throw RelayFailure("no response")
        }
        return r.getOrThrow()
    }

    override fun fetch(filterJson: String, relayUrl: String, timeoutMs: Long): List<String> {
        val url = normalizeUrl(relayUrl) ?: throw RelayFailure("invalid relay url: $relayUrl")
        val subId = "mc-" + Hex.encode(Hex.randomBytes(8))
        val latch = CountDownLatch(1)
        val events = java.util.concurrent.CopyOnWriteArrayList<String>()
        val error = AtomicReference<RelayFailure?>(null)
        val ws = client.newWebSocket(Request.Builder().url(url).build(), object : WebSocketListener() {
            override fun onOpen(webSocket: WebSocket, response: Response) {
                webSocket.send("[\"REQ\",${Json.escape(subId)},$filterJson]")
            }

            override fun onMessage(webSocket: WebSocket, text: String) {
                val arr = parseArray(text) ?: return
                val kind = (arr.getOrNull(0) as? JsonPrimitive)?.content ?: return
                val sid = (arr.getOrNull(1) as? JsonPrimitive)?.content
                when (kind) {
                    "EVENT" -> if (sid == subId) {
                        val ev = arr.getOrNull(2)
                        if (ev != null) events.add(ev.toString())
                    }
                    "EOSE" -> if (sid == subId) {
                        latch.countDown()
                        webSocket.close(1000, "done")
                    }
                    "CLOSED" -> if (sid == subId) {
                        if (events.isEmpty()) {
                            val msg = arr.getOrNull(2)?.toString() ?: ""
                            error.compareAndSet(null, RelayFailure("relay closed subscription: $msg"))
                        }
                        latch.countDown()
                        webSocket.close(1000, "done")
                    }
                }
            }

            override fun onFailure(webSocket: WebSocket, t: Throwable, response: Response?) {
                val detail = if (response != null) "HTTP ${response.code}" else (t.message ?: t.javaClass.simpleName)
                error.compareAndSet(null, RelayFailure(detail))
                latch.countDown()
            }

            override fun onClosed(webSocket: WebSocket, code: Int, reason: String) {
                if (error.get() == null && events.isEmpty()) error.compareAndSet(null, RelayFailure("connection closed ($code)"))
                latch.countDown()
            }
        })
        if (!latch.await(timeoutMs, TimeUnit.MILLISECONDS)) {
            ws.cancel()
            throw RelayFailure("timeout after ${timeoutMs}ms")
        }
        error.get()?.let { throw it }
        return events.toList()
    }

    /** OkHttp's HttpUrl only accepts http/https; ws/wss relay URLs are mapped to their HTTP upgrade equivalents. */
    private fun normalizeUrl(relayUrl: String): okhttp3.HttpUrl? {
        val t = relayUrl.trim()
        val mapped = when {
            t.startsWith("ws://") -> "http://" + t.removePrefix("ws://")
            t.startsWith("wss://") -> "https://" + t.removePrefix("wss://")
            else -> t
        }
        return mapped.toHttpUrlOrNull()
    }

    private fun parseArray(text: String): JsonArray? = try {
        KJ.parseToJsonElement(text) as? JsonArray
    } catch (e: Exception) {
        null
    }
}
