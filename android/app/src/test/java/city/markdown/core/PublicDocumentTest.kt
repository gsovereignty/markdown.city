package city.markdown.core

import kotlinx.coroutines.runBlocking
import org.junit.Assert.assertEquals
import org.junit.Assert.assertFalse
import org.junit.Assert.assertNotEquals
import org.junit.Assert.assertNull
import org.junit.Assert.assertTrue
import org.junit.Test

private class DocumentFakeTransport(
    failing: Set<String> = emptySet(),
    fetchFailing: Set<String> = emptySet(),
    publishFailing: Set<String> = emptySet(),
) : RelayTransport {
    private val lock = Any()
    private var fetchFailing: Set<String> = failing + fetchFailing
    private var publishFailing: Set<String> = failing + publishFailing
    private val publishedByRelay = LinkedHashMap<String, MutableList<String>>()
    private val eventsByRelay = LinkedHashMap<String, MutableList<String>>()

    fun setFetchFailing(relays: Set<String>) {
        synchronized(lock) { fetchFailing = relays }
    }

    fun setPublishFailing(relays: Set<String>) {
        synchronized(lock) { publishFailing = relays }
    }

    override fun publish(eventJson: String, relayUrl: String, timeoutMs: Long): String {
        synchronized(lock) {
            if (relayUrl in publishFailing) throw RelayFailure("connect failed: host unreachable")
            publishedByRelay.getOrPut(relayUrl) { ArrayList() }.add(eventJson)
            eventsByRelay.getOrPut(relayUrl) { ArrayList() }.add(eventJson)
            return NostrEvent.parse(eventJson)?.id ?: "ok"
        }
    }

    override fun fetch(filterJson: String, relayUrl: String, timeoutMs: Long): List<String> {
        synchronized(lock) {
            if (relayUrl in fetchFailing) throw RelayFailure("timeout after 20s")
            return eventsByRelay[relayUrl]?.toList() ?: emptyList()
        }
    }

    fun published(relayUrl: String): List<String> = synchronized(lock) { publishedByRelay[relayUrl]?.toList() ?: emptyList() }
}

class PublicDocumentTest {
    private val noteId = "0f8fad5b-d9cb-469f-a165-70867728950e"
    private val priv = ByteArray(32) { 0x22 }
    private val pubkey = "466d7fcae563e5cb09a0d1870bb580344804617879a14949cf22285f1bae3f27"
    private val body = "# Launch Notes\n\nHello **Nostr**.\n"

    private fun makeNote(
        id: String = noteId,
        title: String = "Launch Notes",
        body: String = this.body,
        tags: List<String> = listOf("markdown", "nostr"),
        updatedAt: Long = 1_766_700_000_000L,
        deleted: Boolean = false,
    ): Note = Note(
        id = id,
        title = title,
        body = body,
        tags = tags,
        createdAt = 1_766_700_000_000L,
        updatedAt = updatedAt,
        deleted = deleted,
        winTs = 0,
        winRank = 0,
        winDevice = "",
        winOpId = "",
    )

    @Test fun deterministicEventAndNaddrVectors() {
        val event = PublicDocument.buildEvent(makeNote(), priv, 1_766_700_100L, 1_766_700_000L)
        assertEquals(30023, event.kind)
        assertEquals(pubkey, event.pubkey)
        assertEquals(1_766_700_100L, event.createdAt)
        assertEquals(body, event.content)
        assertEquals(
            listOf(
                listOf("d", noteId),
                listOf("title", "Launch Notes"),
                listOf("published_at", "1766700000"),
                listOf("t", "markdown"),
                listOf("t", "nostr"),
                listOf("client", "markdown-city"),
            ),
            event.tags,
        )
        assertEquals("470c460cb5a3cdb050616222cd8149239fae1cd038c07316d25d448f929be30f", event.id)
        assertEquals(
            "eeb5a20d683a74a650f4870f97bcdfca02d651d9b7824ec43a80b4a685cec64c31c976a636489117ec940b390c5bd3011bf8ac2d96aee4904fbd0ae029f0926f",
            event.sig,
        )
        assertTrue(event.verify())

        val naddr = PublicDocument.encodeNaddr(noteId, pubkey, 30023, listOf("wss://relay.example"))
        assertEquals(
            "naddr1qqjrqe3cveskgdtz94jrjcmz956rvwtx94snzd3495mnqwpkxumnywpex5cx2qgnwaehxw309aex2mrp0yhx27rpd4cxcegzyprx6l72u437tjcf5rgcwza4sq6ysprp0pu6zj2feu3zshcm4cljwqcyqqq823cspx9c2",
            naddr,
        )
        val noHint = PublicDocument.encodeNaddr(noteId, pubkey, 30023)
        assertEquals("https://markdown.city/#/a/$noHint", PublicDocument.shareUrl(noHint ?: ""))
        assertNull(PublicDocument.encodeNaddr("x", "abc", 30023))
        assertNull(PublicDocument.encodeNaddr("x", pubkey, 30023, listOf("ws://bad relay")))
        assertNull(PublicDocument.encodeNaddr("x", pubkey, -1))
    }

    @Test fun sanitizesTitlesAndTagsToReaderBounds() {
        assertEquals("Hello World", PublicDocument.sanitizeTitle("  Hello\n\tWorld\u0007  "))
        val longTitle = PublicDocument.sanitizeTitle("é".repeat(200))
        assertTrue(longTitle.toByteArray(Charsets.UTF_8).size <= 256)
        assertEquals(128, longTitle.length)
        assertEquals(
            listOf(
                "spaced",
                "ab",
                "x".repeat(48),
                "one",
                "two",
                "three",
                "four",
                "five",
                "six",
                "seven",
            ),
            PublicDocument.sanitizeTags(
                listOf(
                    "  spaced  ",
                    "a\u0001b",
                    "",
                    "x".repeat(60),
                    "spaced",
                    "one", "two", "three", "four", "five", "six", "seven", "eight", "nine", "ten",
                ),
            ),
        )
        val event = PublicDocument.buildEvent(
            makeNote(title = "\u0007", tags = listOf("  spaced  ", "a\u0001b")),
            priv,
            100,
            90,
        )
        assertEquals(
            listOf(
                listOf("d", noteId),
                listOf("published_at", "90"),
                listOf("t", "spaced"),
                listOf("t", "ab"),
                listOf("client", "markdown-city"),
            ),
            event.tags,
        )
    }

    @Test fun rejectsInvalidIdOversizedContentAndOversizedEvent() {
        try {
            PublicDocument.buildEvent(makeNote(id = "Not A Slug"), priv, 10, 10)
            throw AssertionError("expected failure")
        } catch (e: PublicDocument.PublicPublishException) {
            assertEquals("invalid-note", e.code)
        }
        try {
            PublicDocument.buildEvent(makeNote(body = "a".repeat(PublicDocument.MAX_CONTENT_BYTES + 1)), priv, 10, 10)
            throw AssertionError("expected failure")
        } catch (e: PublicDocument.PublicPublishException) {
            assertEquals("content-too-large", e.code)
        }
        try {
            PublicDocument.buildEvent(makeNote(body = "\u0001".repeat(30000)), priv, 10, 10)
            throw AssertionError("expected failure")
        } catch (e: PublicDocument.PublicPublishException) {
            assertEquals("event-too-large", e.code)
        }
    }

    @Test fun publishToWriteRelaysReturnsNaddrAndHints() = runBlocking {
        val transport = DocumentFakeTransport()
        val relays = listOf("wss://relay-a.example", "wss://relay-b.example")
        val result = PublicDocument.publish(makeNote(), priv, relays, transport, 1_766_700_100_000L)
        assertTrue(result.ok)
        assertEquals(1_766_700_100L, result.createdAt)
        assertEquals(1_766_700_100L, result.publishedAt)
        assertEquals(listOf(true, true), result.relays.map { it.ok })
        assertEquals(relays, result.relayHints)
        val expectedNaddr = PublicDocument.encodeNaddr(noteId, pubkey, 30023, relays)
        assertEquals(expectedNaddr, result.naddr)
        assertEquals("https://markdown.city/#/a/$expectedNaddr", result.shareUrl)
        for (relay in relays) {
            val published = transport.published(relay)
            assertEquals(1, published.size)
            val event = NostrEvent.parse(published[0])
            assertEquals(result.eventId, event?.id)
            assertEquals(pubkey, event?.pubkey)
            assertTrue(event?.verify() == true)
            assertTrue(event!!.tags.contains(listOf("d", noteId)))
            assertTrue(event.tags.contains(listOf("published_at", result.publishedAt.toString())))
        }
    }

    @Test fun republishBumpsCreatedAtAndPreservesPublishedAt() = runBlocking {
        val transport = DocumentFakeTransport()
        val relay = "wss://relay-a.example"
        val old = PublicDocument.buildEvent(
            makeNote(title = "Old Title", body = "# Old"),
            priv,
            1_766_700_200L,
            1_766_000_000L,
        )
        transport.publish(old.signedJson(), relay)
        val result = PublicDocument.publish(
            makeNote(title = "New Title", body = "# New"),
            priv,
            listOf(relay),
            transport,
            1_766_700_100_000L,
        )
        assertTrue(result.ok)
        assertEquals(1_766_700_201L, result.createdAt)
        assertEquals(1_766_000_000L, result.publishedAt)
        assertNotEquals(old.id, result.eventId)
        val published = transport.published(relay)
        assertEquals(2, published.size)
        val newer = published.mapNotNull { NostrEvent.parse(it) }.first { it.id == result.eventId }
        assertEquals(1_766_700_201L, newer.createdAt)
        assertTrue(newer.tags.contains(listOf("published_at", "1766000000")))
        assertEquals("# New", newer.content)
        assertTrue(newer.verify())
    }

    @Test fun usesNoteUpdateTimeWhenNewerThanNow() = runBlocking {
        val transport = DocumentFakeTransport()
        val result = PublicDocument.publish(
            makeNote(updatedAt = 1_766_800_000_000L),
            priv,
            listOf("wss://relay-a.example"),
            transport,
            1_766_700_100_000L,
        )
        assertTrue(result.ok)
        assertEquals(1_766_800_000L, result.createdAt)
        assertEquals(1_766_700_100L, result.publishedAt)
    }

    @Test fun partialSuccessLimitsRelayHintsAndReportsFailures() = runBlocking {
        val relays = listOf("wss://r1.example", "wss://r2.example", "wss://r3.example", "wss://r4.example", "wss://r5.example")
        val transport = DocumentFakeTransport(publishFailing = setOf("wss://r2.example"))
        val result = PublicDocument.publish(makeNote(), priv, relays, transport, 1_766_700_100_000L)
        assertTrue(result.ok)
        assertEquals(relays, result.relays.map { it.relay })
        assertEquals(listOf(true, false, true, true, true), result.relays.map { it.ok })
        assertEquals("connect failed: host unreachable", result.relays[1].error)
        assertEquals(listOf("wss://r1.example", "wss://r3.example", "wss://r4.example", "wss://r5.example"), result.relayHints)
        assertEquals(PublicDocument.encodeNaddr(noteId, pubkey, 30023, result.relayHints), result.naddr)
    }

    @Test fun failsCleanlyWhenEveryRelayRejects() = runBlocking {
        val relays = listOf("wss://r1.example", "wss://r2.example")
        val transport = DocumentFakeTransport(publishFailing = relays.toSet())
        val result = PublicDocument.publish(makeNote(), priv, relays, transport, 1_766_700_100_000L)
        assertFalse(result.ok)
        assertEquals("publish-failed", result.code)
        assertEquals("Couldn't publish to any relay.", result.message)
        assertEquals(2, result.relays.size)
        assertTrue(result.relays.all { !it.ok && it.error == "connect failed: host unreachable" })
        assertTrue(result.naddr.isEmpty())
    }

    @Test fun rejectsDeletedOversizedInvalidAndNoRelayInputsWithoutPublishing() = runBlocking {
        val transport = DocumentFakeTransport()
        val relay = "wss://relay-a.example"

        val deleted = PublicDocument.publish(makeNote(deleted = true), priv, listOf(relay), transport, 1_000_000_000L)
        assertFalse(deleted.ok)
        assertEquals("invalid-note", deleted.code)

        val oversized = PublicDocument.publish(
            makeNote(body = "a".repeat(PublicDocument.MAX_CONTENT_BYTES + 1)),
            priv,
            listOf(relay),
            transport,
            1_000_000_000L,
        )
        assertFalse(oversized.ok)
        assertEquals("content-too-large", oversized.code)

        val invalid = PublicDocument.publish(makeNote(id = "bad id"), priv, listOf(relay), transport, 1_000_000_000L)
        assertFalse(invalid.ok)
        assertEquals("invalid-note", invalid.code)

        val noRelays = PublicDocument.publish(makeNote(), priv, emptyList(), transport, 1_000_000_000L)
        assertFalse(noRelays.ok)
        assertEquals("no-relays", noRelays.code)
        assertTrue(transport.published(relay).isEmpty())
    }

    @Test fun lookupFailureReturnsLookupFailedWithoutPublishing() = runBlocking {
        val relays = listOf("wss://r1.example", "wss://r2.example")
        val transport = DocumentFakeTransport(fetchFailing = relays.toSet())
        val result = PublicDocument.publish(makeNote(), priv, relays, transport, 1_766_700_100_000L)
        assertFalse(result.ok)
        assertEquals("lookup-failed", result.code)
        assertEquals("Couldn't check whether this note was already published. Try again.", result.message)
        assertEquals(listOf(false, false), result.relays.map { it.ok })
        assertTrue(result.relays.all { it.error == "timeout after 20s" })
        assertTrue(result.naddr.isEmpty())
        assertTrue(transport.published("wss://r1.example").isEmpty())
        assertTrue(transport.published("wss://r2.example").isEmpty())
    }

    @Test fun unchangedContentReturnsExistingEventWithoutRebroadcast() = runBlocking {
        val transport = DocumentFakeTransport()
        val relays = listOf("wss://r1.example", "wss://r2.example")
        val old = PublicDocument.buildEvent(makeNote(), priv, 1_766_700_200L, 1_766_000_000L)
        transport.publish(old.signedJson(), "wss://r1.example")
        transport.publish(old.signedJson(), "wss://r2.example")
        val result = PublicDocument.publish(makeNote(), priv, relays, transport, 1_766_700_900_000L)
        assertTrue(result.ok)
        assertTrue(result.unchanged)
        assertEquals(old.id, result.eventId)
        assertEquals(1_766_700_200L, result.createdAt)
        assertEquals(1_766_000_000L, result.publishedAt)
        assertEquals(relays, result.relayHints)
        assertEquals(relays, result.relays.map { it.relay })
        assertTrue(result.relays.all { it.ok })
        assertEquals(PublicDocument.encodeNaddr(noteId, pubkey, 30023, relays), result.naddr)
        assertEquals(old.signedJson(), result.eventJson)
        assertEquals(1, transport.published("wss://r1.example").size)
        assertEquals(1, transport.published("wss://r2.example").size)
    }

    @Test fun ignoresTransportFieldsWhenDetectingUnchanged() = runBlocking {
        val transport = DocumentFakeTransport()
        val relay = "wss://r1.example"
        val old = PublicDocument.buildEvent(makeNote(), priv, 1_700_000_000L, 1_600_000_000L)
        transport.publish(old.signedJson(), relay)
        val result = PublicDocument.publish(makeNote(), priv, listOf(relay), transport, 1_766_700_900_000L)
        assertTrue(result.ok)
        assertTrue(result.unchanged)
        assertEquals(old.id, result.eventId)
        assertEquals(1, transport.published(relay).size)
    }

    @Test fun changedTagsProduceNewEvent() = runBlocking {
        val transport = DocumentFakeTransport()
        val relay = "wss://r1.example"
        val old = PublicDocument.buildEvent(makeNote(), priv, 1_766_700_200L, 1_766_000_000L)
        transport.publish(old.signedJson(), relay)
        val result = PublicDocument.publish(
            makeNote(tags = listOf("markdown", "nostr", "extra")),
            priv,
            listOf(relay),
            transport,
            1_766_700_100_000L,
        )
        assertTrue(result.ok)
        assertFalse(result.unchanged)
        assertNotEquals(old.id, result.eventId)
        assertEquals(1_766_700_201L, result.createdAt)
        assertEquals(1_766_000_000L, result.publishedAt)
        assertEquals(2, transport.published(relay).size)
    }

    @Test fun retryFailedRelaysSendsExactEventAndUpdatesHints() = runBlocking {
        val relays = listOf("wss://r1.example", "wss://r2.example", "wss://r3.example", "wss://r4.example")
        val transport = DocumentFakeTransport(publishFailing = setOf("wss://r2.example"))
        val first = PublicDocument.publish(makeNote(), priv, relays, transport, 1_766_700_100_000L)
        assertTrue(first.ok)
        assertFalse(first.unchanged)
        assertEquals(listOf(true, false, true, true), first.relays.map { it.ok })
        assertEquals(listOf("wss://r1.example", "wss://r3.example", "wss://r4.example"), first.relayHints)
        val firstEventJson = transport.published("wss://r1.example").single()
        assertEquals(firstEventJson, first.eventJson)

        transport.setPublishFailing(emptySet())
        val next = PublicDocument.retry(
            eventJson = first.eventJson,
            previousRelays = first.relays,
            transport = transport,
            expectedPubkey = pubkey,
            expectedD = noteId,
        )
        assertTrue(next.ok)
        assertFalse(next.unchanged)
        assertEquals(first.eventJson, next.eventJson)
        assertEquals(first.eventId, next.eventId)
        assertEquals(first.createdAt, next.createdAt)
        assertEquals(first.publishedAt, next.publishedAt)
        assertEquals(relays, next.relays.map { it.relay })
        assertTrue(next.relays.all { it.ok })
        val expectedHints = listOf("wss://r1.example", "wss://r3.example", "wss://r4.example", "wss://r2.example")
        assertEquals(expectedHints, next.relayHints)
        assertEquals(PublicDocument.encodeNaddr(noteId, pubkey, 30023, expectedHints), next.naddr)
        assertEquals(1, transport.published("wss://r1.example").size)
        assertEquals(1, transport.published("wss://r3.example").size)
        assertEquals(listOf(first.eventJson), transport.published("wss://r2.example"))
    }

    @Test fun retryStillFailingKeepsGap() = runBlocking {
        val relays = listOf("wss://r1.example", "wss://r2.example", "wss://r3.example")
        val transport = DocumentFakeTransport(publishFailing = setOf("wss://r2.example"))
        val first = PublicDocument.publish(makeNote(), priv, relays, transport, 1_766_700_100_000L)
        assertTrue(first.ok)
        val next = PublicDocument.retry(first.eventJson, first.relays, transport, expectedPubkey = pubkey, expectedD = noteId)
        assertTrue(next.ok)
        assertEquals(listOf(true, false, true), next.relays.map { it.ok })
        assertEquals("connect failed: host unreachable", next.relays[1].error)
        assertEquals(listOf("wss://r1.example", "wss://r3.example"), next.relayHints)
        assertEquals(first.eventId, next.eventId)
        assertEquals(first.eventJson, next.eventJson)
        assertEquals(1, transport.published("wss://r1.example").size)
        assertTrue(transport.published("wss://r2.example").isEmpty())
    }

    @Test fun retryRejectsWrongAuthorOrNote() = runBlocking {
        val relay = "wss://r1.example"
        val transport = DocumentFakeTransport()
        val first = PublicDocument.publish(makeNote(), priv, listOf(relay), transport, 1_766_700_100_000L)
        assertTrue(first.ok)
        val wrongAuthor = PublicDocument.retry(
            first.eventJson,
            first.relays,
            transport,
            expectedPubkey = "00".repeat(32),
            expectedD = noteId,
        )
        assertFalse(wrongAuthor.ok)
        assertEquals("invalid-note", wrongAuthor.code)
        val wrongNote = PublicDocument.retry(
            first.eventJson,
            first.relays,
            transport,
            expectedPubkey = pubkey,
            expectedD = "another-note",
        )
        assertFalse(wrongNote.ok)
        assertEquals("invalid-note", wrongNote.code)
        val allFailed = PublicDocument.retry(
            first.eventJson,
            first.relays.map { it.copy(ok = false, error = "failed") },
            transport,
            expectedPubkey = pubkey,
            expectedD = noteId,
        )
        assertFalse(allFailed.ok)
        assertEquals("publish-failed", allFailed.code)
        assertEquals(1, transport.published(relay).size)
    }
}
