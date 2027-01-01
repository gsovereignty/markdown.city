package city.markdown.core

import org.junit.Assert.assertEquals
import org.junit.Assert.assertFalse
import org.junit.Assert.assertTrue
import org.junit.Test

class PublicCompareTest {
    private val state = PublicPublishState(
        eventId = "a".repeat(64),
        d = "0f8fad5b-d9cb-469f-a165-70867728950e",
        createdAt = 1000,
        publishedAt = 900,
        naddr = "naddr1test",
        relayHints = listOf("wss://relay.example"),
        relays = listOf(PublicDocument.RelayOutcome("wss://relay.example", true, null)),
        media = emptyList(),
        eventJson = "{}",
        title = "Launch Notes",
        body = "# Launch Notes\n\nHello **Nostr**.\n",
        tags = listOf("markdown", "nostr"),
        metadata = PublicDocument.PublishMetadata("A summary", "", "en"),
        publishedLocallyAt = 1000000,
    )

    @Test fun diffTracksAddedRemovedAndUnchangedLines() {
        val diff = PublicCompare.diffLines("a\nb\nc", "a\nB\nc\nd")
        assertEquals(listOf("a", "c"), diff.filter { it.kind == "same" }.map { it.text })
        assertTrue(diff.any { it.kind == "removed" && it.text == "b" })
        assertTrue(diff.any { it.kind == "added" && it.text == "B" })
        assertTrue(diff.any { it.kind == "added" && it.text == "d" })
        assertEquals(5, diff.size)
    }

    @Test fun diffHandlesEmptyInputsAndFallsBackToBlockDiffForHugeBodies() {
        assertEquals(emptyList<PublicCompare.DiffLine>(), PublicCompare.diffLines("", ""))
        assertEquals(listOf(PublicCompare.DiffLine("added", "x")), PublicCompare.diffLines("", "x"))
        assertEquals(listOf(PublicCompare.DiffLine("removed", "x")), PublicCompare.diffLines("x", ""))
        val bigA = (0 until 401).joinToString("\n") { "a$it" }
        val bigB = (0 until 401).joinToString("\n") { "b$it" }
        val diff = PublicCompare.diffLines(bigA, bigB)
        assertEquals(802, diff.size)
        assertTrue(diff.all { it.kind == "removed" || it.kind == "added" })
    }

    @Test fun reportsNoChangesForIdenticalNormalizedContentAndMetadata() {
        val note = Triple("Launch Notes", state.body, listOf("markdown", "nostr"))
        val result = PublicCompare.comparePublishedState(state, note.first, note.second, note.third)
        assertFalse(result.changed)
        assertEquals(emptyList<String>(), result.changes)
        assertEquals(0, result.addedLines)
        assertEquals(0, result.removedLines)
        assertFalse(PublicCompare.comparePublishedState(state, "  Launch\tNotes  ", note.second, note.third).changed)
        assertFalse(PublicCompare.comparePublishedState(state, note.first, note.second, listOf("  markdown  ", "nostr", "nostr")).changed)
    }

    @Test fun detectsBodyTitleTagsAndMetadataDifferencesWithLineCounts() {
        val note = Triple("Launch Notes", state.body, listOf("markdown", "nostr"))
        val bodyChanged = PublicCompare.comparePublishedState(state, note.first, state.body + "New line\n", note.third)
        assertTrue(bodyChanged.changed)
        assertEquals(listOf("body"), bodyChanged.changes)
        assertEquals(1, bodyChanged.addedLines)
        assertEquals(0, bodyChanged.removedLines)

        val all = PublicCompare.comparePublishedState(
            state,
            "Renamed",
            state.body,
            listOf("other"),
            PublicDocument.PublishMetadataInput("New summary", "https://cdn.example/${"ab".repeat(32)}.png", "fr"),
        )
        assertTrue(all.changed)
        assertEquals(listOf("title", "tags", "summary", "cover image", "language"), all.changes)
    }

    @Test fun treatsAbsentAndEmptyOptionalMetadataAsEquivalent() {
        val emptyState = state.copy(metadata = PublicDocument.PublishMetadata("", "", ""))
        val result = PublicCompare.comparePublishedState(
            emptyState,
            "Launch Notes",
            state.body,
            listOf("markdown", "nostr"),
            PublicDocument.PublishMetadataInput("", "", ""),
        )
        assertFalse(result.changed)
    }
}
