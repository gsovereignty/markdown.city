package city.markdown.core

import org.junit.Assert.assertEquals
import org.junit.Test

class NoteHistoryTest {
    private val noteId = "0b6f0c0e-7a1e-4f1a-9a57-0e7a9f1e2b10"

    private fun put(opId: String, ts: Long, device: String, title: String, body: String, tags: List<String>) =
        Operation(
            op = "put",
            id = noteId,
            title = title,
            body = body,
            tags = tags,
            createdAt = 1_766_700_000_000L,
            updatedAt = ts,
            device = device,
            opId = opId,
        )

    @Test
    fun versionsAreNewestFirstExcludeDeletesAndDeduplicate() {
        val ops = listOf(
            put("0000000000000001", 1_000L, "device-a", "One", "body one", listOf("a")),
            put("0000000000000002", 2_000L, "device-a", "Two", "body two", listOf("a", "b")),
            Operation(
                op = "delete",
                id = noteId,
                deletedAt = 2_500L,
                device = "device-b",
                opId = "0000000000000003",
            ),
            put("0000000000000002", 2_000L, "device-a", "Two", "body two", listOf("a", "b")),
            put("0000000000000004", 3_000L, "device-b", "Four", "body four", emptyList()),
        )
        val versions = NoteHistory.versions(ops)
        assertEquals(listOf("body four", "body two", "body one"), versions.map { it.body })
        assertEquals(listOf("0000000000000004", "0000000000000002", "0000000000000001"), versions.map { it.opId })
        assertEquals(3_000L, versions[0].timestamp)
        assertEquals(listOf("a", "b"), versions[1].tags)
        assertEquals("device-b", versions[0].device)
    }

    @Test
    fun restoringAnOlderVersionCreatesANewWinningEdit() {
        val store = TestStore()
        val identity = SyncEngine.newIdentity()
        var now = 1_766_700_000_000L
        val engine = SyncEngine(store, identity) { now }
        val n = engine.createNote("Title", "v1 body", listOf("one"))
        now += 1_000
        engine.updateNote(n.id, "Title 2", "v2 body", listOf("two"))
        now += 1_000
        engine.updateNote(n.id, "Title 3", "v3 body", listOf("three"))

        val versions = NoteHistory.versions(store.allOps(n.id))
        assertEquals(listOf("v3 body", "v2 body", "v1 body"), versions.map { it.body })
        val older = versions.last()

        now += 1_000
        val restored = engine.updateNote(n.id, older.title, older.body, older.tags)
        assertEquals("v1 body", restored.body)
        assertEquals("Title", restored.title)
        assertEquals(listOf("one"), restored.tags)
        assertEquals(now, restored.updatedAt)

        val after = NoteHistory.versions(store.allOps(n.id))
        assertEquals(4, after.size)
        assertEquals("v1 body", after.first().body)
        assertEquals("v3 body", after[1].body)
        assertEquals(4, store.opCount())
        assertEquals(4, store.outboxPendingCount())
        assertEquals(after.first().opId, restored.winOpId)
    }

    @Test
    fun entriesIncludeDeletesActionsAndSupersededState() {
        val ops = listOf(
            put("0000000000000001", 1_000L, "device-a", "One", "body one", listOf("a")),
            put("0000000000000002", 2_000L, "device-a", "Two", "body two", emptyList()),
            Operation(
                op = "delete",
                id = noteId,
                deletedAt = 3_000L,
                device = "device-b",
                opId = "0000000000000003",
            ),
            put("0000000000000004", 4_000L, "device-b", "Four", "body four", listOf("x")),
        )
        val entries = NoteHistory.entries(ops, currentWinOpId = "0000000000000004")
        assertEquals(listOf("0000000000000004", "0000000000000003", "0000000000000002", "0000000000000001"), entries.map { it.opId })
        assertEquals(listOf("edited", "deleted", "edited", "created"), entries.map { it.action })
        assertEquals(listOf("put", "delete", "put", "put"), entries.map { it.opKind })
        assertEquals(listOf(true, false, false, false), entries.map { it.isCurrent })
        assertEquals(listOf(false, true, true, true), entries.map { it.superseded })
        assertEquals("", entries[1].title)
        assertEquals("", entries[1].body)
        assertEquals(emptyList<String>(), entries[1].tags)
        assertEquals(3_000L, entries[1].timestamp)
        assertEquals("device-b", entries[1].device)
        assertEquals("body four", entries[0].body)
        assertEquals("body one", entries[3].body)
        assertEquals(entries[1], NoteHistory.previousEntry(entries, "0000000000000004"))
        assertEquals(entries[2], NoteHistory.previousEntry(entries, "0000000000000003"))
        assertEquals(null, NoteHistory.previousEntry(entries, "0000000000000001"))

        // A delete can be the current winning operation.
        val deletedCurrent = NoteHistory.entries(ops.take(3), currentWinOpId = "0000000000000003")
        assertEquals(listOf("0000000000000003", "0000000000000002", "0000000000000001"), deletedCurrent.map { it.opId })
        assertEquals(listOf(true, false, false), deletedCurrent.map { it.isCurrent })
        assertEquals("deleted", deletedCurrent[0].action)
        assertEquals("deleted", NoteHistory.entries(ops.take(3), currentWinOpId = "0000000000000003")[0].action)
    }
}
