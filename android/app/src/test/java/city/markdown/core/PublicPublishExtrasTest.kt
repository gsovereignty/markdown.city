package city.markdown.core

import kotlinx.coroutines.CompletableDeferred
import kotlinx.coroutines.Dispatchers
import kotlinx.coroutines.async
import kotlinx.coroutines.runBlocking
import kotlinx.coroutines.withTimeout
import org.junit.Assert.assertEquals
import org.junit.Assert.assertFalse
import org.junit.Assert.assertNotNull
import org.junit.Assert.assertNull
import org.junit.Assert.assertTrue
import org.junit.Test
import java.util.concurrent.ConcurrentHashMap
import java.util.concurrent.CountDownLatch
import java.util.concurrent.TimeUnit

private class PublishTestTransport(
    private val fetchFailing: Set<String> = emptySet(),
    private val publishFailing: Set<String> = emptySet(),
) : RelayTransport {
    val publishedByRelay = LinkedHashMap<String, MutableList<String>>()
    val eventsByRelay = LinkedHashMap<String, MutableList<String>>()
    private var fetchFail: Set<String> = fetchFailing
    private var publishFail: Set<String> = publishFailing

    fun setPublishFailing(relays: Set<String>) { publishFail = relays }

    override fun publish(eventJson: String, relayUrl: String, timeoutMs: Long): String {
        synchronized(this) {
            if (relayUrl in publishFail) throw RelayFailure("connect failed: host unreachable")
            publishedByRelay.getOrPut(relayUrl) { ArrayList() }.add(eventJson)
            eventsByRelay.getOrPut(relayUrl) { ArrayList() }.add(eventJson)
            return NostrEvent.parse(eventJson)?.id ?: "ok"
        }
    }

    override fun fetch(filterJson: String, relayUrl: String, timeoutMs: Long): List<String> {
        synchronized(this) {
            if (relayUrl in fetchFail) throw RelayFailure("timeout after 20s")
            return eventsByRelay[relayUrl]?.toList() ?: emptyList()
        }
    }

    fun published(relayUrl: String): List<String> = synchronized(this) { publishedByRelay[relayUrl]?.toList() ?: emptyList() }
    fun addEvent(relayUrl: String, eventJson: String) {
        synchronized(this) {
            eventsByRelay.getOrPut(relayUrl) { ArrayList() }.add(eventJson)
        }
    }
}

private class DeferredPublishTransport : RelayTransport {
    private val started = ConcurrentHashMap<String, CountDownLatch>()
    private val release = ConcurrentHashMap<String, CountDownLatch>()
    val published = ConcurrentHashMap<String, MutableList<String>>()

    fun gate(relay: String) {
        started[relay] = CountDownLatch(1)
        release[relay] = CountDownLatch(1)
    }

    fun awaitStarted(relay: String): Boolean = started[relay]?.await(5, TimeUnit.SECONDS) ?: true
    fun release(relay: String) { release[relay]?.countDown() }

    override fun publish(eventJson: String, relayUrl: String, timeoutMs: Long): String {
        started[relayUrl]?.countDown()
        release[relayUrl]?.await(5, TimeUnit.SECONDS)
        synchronized(published) { published.getOrPut(relayUrl) { ArrayList() }.add(eventJson) }
        return NostrEvent.parse(eventJson)?.id ?: "ok"
    }

    override fun fetch(filterJson: String, relayUrl: String, timeoutMs: Long): List<String> = emptyList()
}

private fun testTlv(type: Int, value: ByteArray): ByteArray {
    val out = ByteArray(2 + value.size)
    out[0] = type.toByte()
    out[1] = value.size.toByte()
    value.copyInto(out, 2)
    return out
}

private fun testNpub(pubHex: String): String = Bech32.encode("npub", Hex.decode(pubHex)!!)
private fun testNote(idHex: String): String = Bech32.encode("note", Hex.decode(idHex)!!)
private fun testNprofile(pubHex: String, relays: List<String>): String {
    val payload = testTlv(0, Hex.decode(pubHex)!!) + relays.fold(ByteArray(0)) { acc, r -> acc + testTlv(1, r.toByteArray(Charsets.UTF_8)) }
    return Bech32.encode("nprofile", payload)
}
private fun testNevent(idHex: String, authorHex: String?, kind: Int?, relays: List<String>): String {
    var payload = testTlv(0, Hex.decode(idHex)!!)
    for (r in relays) payload += testTlv(1, r.toByteArray(Charsets.UTF_8))
    if (authorHex != null) payload += testTlv(2, Hex.decode(authorHex)!!)
    if (kind != null) payload += testTlv(3, byteArrayOf(((kind ushr 24) and 0xff).toByte(), ((kind ushr 16) and 0xff).toByte(), ((kind ushr 8) and 0xff).toByte(), (kind and 0xff).toByte()))
    return Bech32.encode("nevent", payload)
}

class PublicPublishExtrasTest {
    private val noteId = "0f8fad5b-d9cb-469f-a165-70867728950e"
    private val priv = ByteArray(32) { 0x22 }
    private val pubkey = "466d7fcae563e5cb09a0d1870bb580344804617879a14949cf22285f1bae3f27"
    private val body = "# Launch Notes\n\nHello **Nostr**.\n"
    private val hashA = "aa".repeat(32)
    private val hashB = "bb".repeat(32)

    private fun makeNote(
        id: String = noteId,
        title: String = "Launch Notes",
        body: String = this.body,
        tags: List<String> = listOf("markdown", "nostr"),
        updatedAt: Long = 1_766_700_000_000L,
    ): Note = Note(id, title, body, tags, 1_766_700_000_000L, updatedAt, false, 0, 0, "", "")

    @Test fun emitsOptionalMetadataLanguageAndValidatedReferenceTagsWithHints() {
        val refBody = listOf(
            "# References",
            "",
            "nostr:" + testNpub(pubkey),
            "nostr:" + testNpub(pubkey),
            "nostr:" + testNprofile(pubkey, listOf("wss://profile.example")),
            "nostr:" + testNote("11".repeat(32)),
            "nostr:" + testNevent("22".repeat(32), pubkey, 1, listOf("wss://hint.example")),
            "nostr:" + PublicDocument.encodeNaddr("doc-1", pubkey, 30023, listOf("wss://doc.example")),
            "nostr:npub1notavalidentity",
            "not a reference",
        ).joinToString("\n")
        val event = PublicDocument.buildEvent(
            makeNote(body = refBody),
            priv,
            1000,
            900,
            PublicDocument.PublishMetadataInput(
                summary = "  A short summary \n ",
                image = "https://cdn.example/$hashA.png",
                language = "fr",
            ),
        )
        assertTrue(event.tags.contains(listOf("summary", "A short summary")))
        assertTrue(event.tags.contains(listOf("image", "https://cdn.example/$hashA.png")))
        assertTrue(event.tags.contains(listOf("L", "ISO-639-1")))
        assertTrue(event.tags.contains(listOf("l", "fr", "ISO-639-1")))
        assertFalse(event.tags.contains(listOf("language", "fr")))
        assertEquals(listOf(listOf("p", pubkey, "wss://profile.example")), event.tags.filter { it[0] == "p" })
        assertTrue(event.tags.contains(listOf("e", "11".repeat(32))))
        assertTrue(event.tags.contains(listOf("e", "22".repeat(32), "wss://hint.example")))
        assertTrue(event.tags.contains(listOf("a", "30023:$pubkey:doc-1", "wss://doc.example")))
        assertEquals(1, event.tags.count { it[0] == "p" })
        assertEquals(2, event.tags.count { it[0] == "e" })
        assertEquals(1, event.tags.count { it[0] == "a" })
        assertTrue(event.verify())
    }

    @Test fun tagOrderMatchesWebAndOmitsEmptyOptionalMetadata() {
        val event = PublicDocument.buildEvent(
            makeNote(),
            priv,
            100,
            90,
            PublicDocument.PublishMetadataInput(
                summary = "A summary",
                image = "https://cdn.example/$hashA.png",
                language = "fr",
            ),
        )
        assertEquals(
            listOf(
                listOf("d", noteId),
                listOf("title", "Launch Notes"),
                listOf("summary", "A summary"),
                listOf("image", "https://cdn.example/$hashA.png"),
                listOf("published_at", "90"),
                listOf("L", "ISO-639-1"),
                listOf("l", "fr", "ISO-639-1"),
                listOf("t", "markdown"),
                listOf("t", "nostr"),
                listOf("client", "markdown-city"),
            ),
            event.tags,
        )
        val plain = PublicDocument.buildEvent(makeNote(), priv, 100, 90)
        assertFalse(plain.tags.any { it[0] == "summary" || it[0] == "image" || it[0] == "L" || it[0] == "l" })
        assertEquals(
            listOf(
                listOf("d", noteId),
                listOf("title", "Launch Notes"),
                listOf("published_at", "90"),
                listOf("t", "markdown"),
                listOf("t", "nostr"),
                listOf("client", "markdown-city"),
            ),
            plain.tags,
        )
    }

    @Test fun clampsOversizedSummaryTo300Utf8Bytes() {
        val clamped = PublicDocument.buildEvent(
            makeNote(),
            priv,
            100,
            90,
            PublicDocument.PublishMetadataInput(summary = "é".repeat(200), language = "en", image = ""),
        )
        val summary = clamped.tags.first { it[0] == "summary" }[1]
        assertTrue(summary.toByteArray(Charsets.UTF_8).size <= 300)
        assertEquals("é".repeat(150), summary)
        assertTrue(clamped.tags.contains(listOf("l", "en", "ISO-639-1")))
    }

    @Test fun rejectsInvalidCoverUrlsAndLanguageCodesBeforeSigning() {
        fun codeOf(block: () -> Unit): String = try { block(); "" } catch (e: PublicDocument.PublicPublishException) { e.code }
        for (image in listOf("http://cdn.example/$hashA.png", "https://user:pass@cdn.example/a.png", "javascript:alert(1)")) {
            assertEquals(
                "invalid-note",
                codeOf { PublicDocument.buildEvent(makeNote(), priv, 100, 90, PublicDocument.PublishMetadataInput(image = image)) },
            )
        }
        for (language in listOf("eng", "1a", "english", "en-US")) {
            assertEquals(
                "invalid-note",
                codeOf { PublicDocument.buildEvent(makeNote(), priv, 100, 90, PublicDocument.PublishMetadataInput(language = language)) },
            )
        }
        // Lowercase normalization accepts uppercase input like web.
        val upper = PublicDocument.buildEvent(makeNote(), priv, 100, 90, PublicDocument.PublishMetadataInput(language = "EN"))
        assertTrue(upper.tags.contains(listOf("l", "en", "ISO-639-1")))
    }

    @Test fun boundsReferenceTagsAndKeepsTotalTagCountUnder100() {
        val lines = ArrayList<String>()
        lines.add("# Many")
        for (i in 0 until 60) {
            lines.add("nostr:" + PublicDocument.encodeNaddr("ref-$i", pubkey, 30023, emptyList()))
        }
        val manyTags = (0 until 10).map { "topic$it" }
        val event = PublicDocument.buildEvent(
            makeNote(body = lines.joinToString("\n"), tags = manyTags),
            priv,
            100,
            90,
            PublicDocument.PublishMetadataInput(
                summary = "s",
                image = "https://cdn.example/$hashB.png",
                language = "en",
            ),
        )
        assertTrue(event.tags.size <= 100)
        val aCount = event.tags.count { it[0] == "a" }
        assertTrue(aCount <= 32)
        assertTrue(aCount > 10)
        assertEquals("client", event.tags.last()[0])
    }

    @Test fun ignoresMalformedWrongKindAndDuplicateReferencesWithoutLeakingContent() {
        val malformed = listOf(
            "nostr:note1invalid",
            "nostr:npub1" + "q".repeat(100),
            "nostr:nevent1bad",
            "nostr:naddr1bad",
        ).joinToString(" ")
        val event = PublicDocument.buildEvent(makeNote(body = malformed), priv, 100, 90)
        assertEquals(emptyList<List<String>>(), event.tags.filter { it[0] == "p" || it[0] == "e" || it[0] == "a" })

        // nprofile with an invalid relay hint still emits the pubkey tag without the hint.
        val body = "nostr:" + testNprofile(pubkey, listOf("ws://insecure.example", "wss://ok.example"))
        val hinted = PublicDocument.buildEvent(makeNote(body = body), priv, 100, 90)
        assertEquals(listOf(listOf("p", pubkey, "wss://ok.example")), hinted.tags.filter { it[0] == "p" })
    }

    @Test fun metadataChangesAreRealChangesForIdempotentPublish() {
        val meta = PublicDocument.PublishMetadataInput("One", "https://cdn.example/$hashA.png", "en")
        val first = PublicDocument.buildEvent(makeNote(), priv, 100, 90, meta)
        assertTrue(PublicDocument.isUnchanged(makeNote(), first, PublicDocument.PublishMetadataInput("One", "https://cdn.example/$hashA.png", "en")))
        assertFalse(PublicDocument.isUnchanged(makeNote(), first, PublicDocument.PublishMetadataInput("Two", "https://cdn.example/$hashA.png", "en")))
        assertFalse(PublicDocument.isUnchanged(makeNote(), first, PublicDocument.PublishMetadataInput("One", "", "en")))
        assertFalse(PublicDocument.isUnchanged(makeNote(), first, PublicDocument.PublishMetadataInput("One", "https://cdn.example/$hashA.png", "fr")))
        assertFalse(PublicDocument.isUnchanged(makeNote(), first))
        val noMeta = PublicDocument.buildEvent(makeNote(), priv, 100, 90)
        assertTrue(PublicDocument.isUnchanged(makeNote(), noMeta))
        assertTrue(PublicDocument.isUnchanged(makeNote(), noMeta, PublicDocument.PublishMetadataInput("", "", "")))
    }

    private val pngBytes = byteArrayOf(0x89.toByte(), 0x50, 0x4e, 0x47, 0x0d, 0x0a, 0x1a, 0x0a, 1, 2, 3, 4)
    private val pngHash = Hex.encode(Crypto.sha256(pngBytes))
    private val pngImageUrl = "https://origin.example/$pngHash.png"

    private fun pngDescriptor(server: String): String =
        "{\"url\":\"$server/$pngHash.png\",\"sha256\":\"$pngHash\",\"size\":${pngBytes.size},\"type\":\"image/png\",\"uploaded\":1766700000}"

    private fun blossomHttp(handler: ((BlossomHttpRequest) -> BlossomHttpResponse)? = null): FakeBlossomHttp {
        return FakeBlossomHttp { req ->
            if (handler != null) {
                handler(req)
            } else when {
                req.method == "POST" && req.url.startsWith("https://mirror.example/") ->
                    BlossomHttpResponse(200, emptyMap(), pngDescriptor("https://mirror.example").toByteArray())
                req.method == "GET" && req.url == pngImageUrl ->
                    BlossomHttpResponse(200, mapOf("content-type" to "image/png"), pngBytes)
                req.method == "PUT" && req.url.startsWith("https://mirror.example/") ->
                    BlossomHttpResponse(200, emptyMap(), pngDescriptor("https://mirror.example").toByteArray())
                else -> BlossomHttpResponse(404, emptyMap(), "not found".toByteArray())
            }
        }
    }

    @Test fun mirrorsHashAddressedImagesAndSkipsExistingSourceServer() = runBlocking {
        val transport = PublishTestTransport()
        val http = blossomHttp()
        val progress = ArrayList<PublicDocument.PublishProgress>()
        val note = makeNote(body = "# Pic\n\n![pic]($pngImageUrl)\n")
        val result = PublicDocument.publish(
            note, priv, listOf("wss://relay-a.example"), transport, 1766700100000L,
            mediaServers = listOf("https://origin.example", "https://mirror.example"),
            http = http,
            onProgress = { progress.add(it) },
        )
        assertTrue(result.ok)
        assertEquals(
            listOf(
                PublicDocument.MediaOutcome("https://origin.example", pngHash, true, null, pngImageUrl),
                PublicDocument.MediaOutcome("https://mirror.example", pngHash, true, null, "https://mirror.example/$pngHash.png"),
            ),
            result.media,
        )
        assertEquals(listOf("OPTIONS", "POST"), http.calls.map { it.method })
        assertEquals("https://mirror.example/$pngHash", http.calls[1].url)
        assertEquals(pngImageUrl, http.calls[1].body!!.toString(Charsets.UTF_8).trim())
        assertTrue(progress.any { it is PublicDocument.PublishProgress.Media && it.status == "start" && it.server == "https://origin.example" })
        assertTrue(progress.any { it is PublicDocument.PublishProgress.Media && it.status == "ok" && it.server == "https://mirror.example" })
    }

    @Test fun keepsRelayPublishSuccessfulWhenMediaFailsAndRecordsGap() = runBlocking {
        val transport = PublishTestTransport()
        val http = blossomHttp { req ->
            when {
                req.method == "POST" -> BlossomHttpResponse(500, mapOf("x-reason" to "maintenance"), "server busy".toByteArray())
                req.method == "GET" && req.url == pngImageUrl -> BlossomHttpResponse(200, mapOf("content-type" to "image/png"), pngBytes)
                req.method == "PUT" -> BlossomHttpResponse(500, mapOf("x-reason" to "maintenance"), "disk full".toByteArray())
                else -> BlossomHttpResponse(404, emptyMap(), "not found".toByteArray())
            }
        }
        val note = makeNote(body = "# Pic\n\n![pic]($pngImageUrl)\n")
        val result = PublicDocument.publish(
            note, priv, listOf("wss://relay-a.example"), transport, 1766700100000L,
            mediaServers = listOf("https://mirror.example"),
            http = http,
        )
        assertTrue(result.ok)
        assertEquals(listOf(PublicDocument.RelayOutcome("wss://relay-a.example", true, null)), result.relays)
        assertEquals(1, result.media.size)
        val m = result.media[0]
        assertEquals("https://mirror.example", m.server)
        assertEquals(pngHash, m.sha256)
        assertFalse(m.ok)
        assertNull(m.url)
        assertTrue(m.error!!.contains("maintenance"))
    }

    @Test fun retriesOnlyFailedMediaDestinationsWithExactSignedEvent() = runBlocking {
        val transport = PublishTestTransport()
        var failMirror = true
        val calls = ArrayList<String>()
        val http = blossomHttp { req ->
            calls.add("${req.method} ${req.url}")
            when {
                req.method == "POST" && failMirror -> BlossomHttpResponse(503, mapOf("x-reason" to "later"), "busy".toByteArray())
                req.method == "POST" -> BlossomHttpResponse(200, emptyMap(), pngDescriptor("https://mirror.example").toByteArray())
                req.method == "GET" && req.url == pngImageUrl -> BlossomHttpResponse(200, mapOf("content-type" to "image/png"), pngBytes)
                req.method == "PUT" && failMirror -> BlossomHttpResponse(503, mapOf("x-reason" to "later"), "busy".toByteArray())
                req.method == "PUT" -> BlossomHttpResponse(200, emptyMap(), pngDescriptor("https://mirror.example").toByteArray())
                else -> BlossomHttpResponse(404, emptyMap(), "no".toByteArray())
            }
        }
        val note = makeNote(body = "# Pic\n\n![pic]($pngImageUrl)\n")
        val first = PublicDocument.publish(
            note, priv, listOf("wss://relay-a.example", "wss://relay-b.example"), transport, 1766700100000L,
            mediaServers = listOf("https://origin.example", "https://mirror.example"),
            http = http,
        )
        assertTrue(first.ok)
        assertEquals(1, first.media.count { !it.ok })
        val callsBeforeRetry = calls.size
        failMirror = false
        val retried = PublicDocument.retry(
            eventJson = first.eventJson,
            previousRelays = first.relays,
            transport = transport,
            expectedPubkey = pubkey,
            expectedD = noteId,
            previousMedia = first.media,
            identityPriv = priv,
            http = http,
        )
        assertTrue(retried.ok)
        assertEquals(first.eventId, retried.eventId)
        assertEquals(first.eventJson, retried.eventJson)
        assertEquals(first.createdAt, retried.createdAt)
        assertEquals(first.publishedAt, retried.publishedAt)
        assertEquals(first.relays, retried.relays)
        assertTrue(retried.media.all { it.ok })
        assertEquals("https://mirror.example/$pngHash.png", retried.media.first { it.server == "https://mirror.example" }.url)
        assertEquals(
            listOf("OPTIONS https://mirror.example/$pngHash", "POST https://mirror.example/$pngHash"),
            calls.subList(callsBeforeRetry, calls.size),
        )
    }

    @Test fun mediaRetryReportsGapWithoutSigningKeyAndIgnoresNonBlossomImages() = runBlocking {
        val transport = PublishTestTransport()
        val http = blossomHttp()
        val nonBlossom = PublicDocument.publish(
            makeNote(body = "![bad](https://tracker.example/pixel.png)"), priv, listOf("wss://relay-a.example"), transport, 1766700100000L,
            mediaServers = listOf("https://mirror.example"),
            http = http,
        )
        assertTrue(nonBlossom.ok)
        assertEquals(emptyList<PublicDocument.MediaOutcome>(), nonBlossom.media)
        assertEquals(0, http.calls.size)

        val noServers = PublicDocument.publish(
            makeNote(body = "![pic]($pngImageUrl)"), priv, listOf("wss://relay-a.example"), transport, 1766700100000L,
            mediaServers = emptyList(),
            http = http,
        )
        assertTrue(noServers.ok)
        assertEquals(emptyList<PublicDocument.MediaOutcome>(), noServers.media)
        assertEquals(0, http.calls.size)

        val retryTransport = PublishTestTransport()
        val first = PublicDocument.publish(
            makeNote(body = "![pic]($pngImageUrl)"), priv, listOf("wss://relay-a.example"), retryTransport, 1766700100000L,
            mediaServers = listOf("https://origin.example"),
            http = http,
        )
        assertTrue(first.ok)
        val failed = first.media[0].copy(ok = false, error = "busy", url = null)
        val retried = PublicDocument.retry(
            eventJson = first.eventJson,
            previousRelays = first.relays,
            transport = retryTransport,
            previousMedia = listOf(failed),
        )
        assertTrue(retried.ok)
        assertEquals(PublicDocument.MediaOutcome("https://origin.example", pngHash, false, "Signing key unavailable.", null), retried.media[0])
    }

    @Test fun streamsRelayCompletionOrderAndLookupStatus() = runBlocking {
        val transport = DeferredPublishTransport()
        val relays = listOf("wss://r1.example", "wss://r2.example")
        transport.gate("wss://r1.example")
        transport.gate("wss://r2.example")
        val progress = ArrayList<PublicDocument.PublishProgress>()
        val published = CompletableDeferred<PublicDocument.PublishResult>()
        val job = async(Dispatchers.Default) {
            val result = PublicDocument.publish(
                makeNote(), priv, relays, transport, 1766700100000L,
                onProgress = { synchronized(progress) { progress.add(it) } },
            )
            published.complete(result)
        }
        assertTrue(transport.awaitStarted("wss://r1.example"))
        assertTrue(transport.awaitStarted("wss://r2.example"))
        withTimeout(5000) {
            while (synchronized(progress) { progress.size } < 3) {
                Thread.sleep(5)
            }
        }
        synchronized(progress) {
            assertEquals(PublicDocument.PublishProgress.LookupDone(2, false), progress[0])
            assertEquals(PublicDocument.PublishProgress.Relay("start", "wss://r1.example"), progress[1])
            assertEquals(PublicDocument.PublishProgress.Relay("start", "wss://r2.example"), progress[2])
        }
        transport.release("wss://r2.example")
        withTimeout(5000) {
            while (synchronized(progress) { progress.none { it == PublicDocument.PublishProgress.Relay("ok", "wss://r2.example") } }) {
                Thread.sleep(5)
            }
        }
        assertEquals(PublicDocument.PublishProgress.Relay("ok", "wss://r2.example"), synchronized(progress) { progress.last() })
        transport.release("wss://r1.example")
        val result = withTimeout(5000) { published.await() }
        job.await()
        assertTrue(result.ok)
        assertEquals(PublicDocument.PublishProgress.Relay("ok", "wss://r1.example"), synchronized(progress) { progress.last() })
    }

    @Test fun emitsErrorProgressForFailedRelaysAndRetriesOnlyFailedRelays() = runBlocking {
        val transport = PublishTestTransport(publishFailing = setOf("wss://r2.example"))
        val progress = ArrayList<PublicDocument.PublishProgress>()
        val first = PublicDocument.publish(
            makeNote(), priv, listOf("wss://r1.example", "wss://r2.example"), transport, 1766700100000L,
            onProgress = { progress.add(it) },
        )
        assertTrue(first.ok)
        assertTrue(progress.any { it == PublicDocument.PublishProgress.Relay("error", "wss://r2.example", "connect failed: host unreachable") })
        progress.clear()
        transport.setPublishFailing(emptySet())
        val retried = PublicDocument.retry(first.eventJson, first.relays, transport, onProgress = { progress.add(it) })
        assertTrue(retried.ok)
        assertEquals(
            listOf(
                PublicDocument.PublishProgress.Relay("start", "wss://r2.example"),
                PublicDocument.PublishProgress.Relay("ok", "wss://r2.example"),
            ),
            progress,
        )
    }

    @Test fun persistsNormalizedPublishMetadataAndLastPublishedState() = runBlocking {
        val store = TestStore()
        val transport = PublishTestTransport()
        val metadata = PublicPublishStore.setMetadata(
            store,
            noteId,
            PublicDocument.PublishMetadataInput("  Summary  ", "https://cdn.example/$pngHash.png", "en"),
        )
        assertEquals(PublicDocument.PublishMetadata("Summary", "https://cdn.example/$pngHash.png", "en"), metadata)
        assertEquals(metadata, PublicPublishStore.getMetadata(store, noteId))
        val note = makeNote(body = "# State\n\nBody", tags = listOf("tag"))
        val result = PublicDocument.publish(
            note, priv, listOf("wss://relay-a.example"), transport, 1766700100000L,
            metadata = PublicDocument.PublishMetadataInput(metadata.summary, metadata.image, metadata.language),
        )
        assertTrue(result.ok)
        val published = NostrEvent.parse(transport.published("wss://relay-a.example")[0])!!
        assertTrue(published.tags.contains(listOf("summary", "Summary")))
        assertTrue(published.tags.contains(listOf("image", "https://cdn.example/$pngHash.png")))
        assertTrue(published.tags.contains(listOf("L", "ISO-639-1")))
        assertTrue(published.tags.contains(listOf("l", "en", "ISO-639-1")))
        val state = PublicPublishStore.saveState(store, noteId, note.title, note.body, note.tags, metadata, result, 1766700100000L)
        assertEquals(result.eventId, state.eventId)
        assertEquals(noteId, state.d)
        assertEquals("# State\n\nBody", state.body)
        assertEquals(listOf("tag"), state.tags)
        assertEquals(metadata, state.metadata)
        assertEquals(1766700100000L, state.publishedLocallyAt)
        assertEquals(result.eventJson, state.eventJson)
        val loaded = PublicPublishStore.getState(store, noteId)
        assertEquals(state, loaded)

        // Unchanged publish returns empty media and keeps the existing event.
        val unchanged = PublicDocument.publish(
            note, priv, listOf("wss://relay-a.example"), transport, 1766700200000L,
            metadata = PublicDocument.PublishMetadataInput(metadata.summary, metadata.image, metadata.language),
        )
        assertTrue(unchanged.ok)
        assertTrue(unchanged.unchanged)
        assertEquals(emptyList<PublicDocument.MediaOutcome>(), unchanged.media)

        assertNull(PublicPublishStore.getState(store, "missing-note"))
        assertEquals(PublicDocument.PublishMetadata(), PublicPublishStore.getMetadata(store, "missing-note"))
        store.setSetting(PublicPublishStore.STATE_PREFIX + "bad", "{not json")
        assertNull(PublicPublishStore.getState(store, "bad"))
        store.setSetting(PublicPublishStore.META_PREFIX + "bad", "{not json")
        assertEquals(PublicDocument.PublishMetadata(), PublicPublishStore.getMetadata(store, "bad"))
    }
}
