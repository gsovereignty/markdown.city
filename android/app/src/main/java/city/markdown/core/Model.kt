package city.markdown.core

import kotlinx.serialization.json.Json as KJ
import kotlinx.serialization.json.JsonArray
import kotlinx.serialization.json.JsonObject
import kotlinx.serialization.json.JsonPrimitive
import kotlinx.serialization.json.jsonObject
import kotlinx.serialization.json.jsonPrimitive
import kotlinx.serialization.json.longOrNull
import java.util.UUID

data class Note(
    val id: String,
    val title: String,
    val body: String,
    val tags: List<String>,
    val createdAt: Long,
    val updatedAt: Long,
    val deleted: Boolean,
    val winTs: Long,
    val winRank: Int,
    val winDevice: String,
    val winOpId: String,
)

/** One immutable saved version of a note, projected from a `put` operation. */
data class NoteVersion(
    val opId: String,
    val timestamp: Long,
    val title: String,
    val body: String,
    val tags: List<String>,
    val device: String,
)

/**
 * One history row for a note including puts and delete tombstones (Agent Tooling Spec §12.1).
 * `opKind` is `put` or `delete`; `action` is `created`, `edited`, or `deleted`;
 * `superseded` is the inverse of `isCurrent` (only the winning operation is current).
 */
data class NoteHistoryEntry(
    val opId: String,
    val opKind: String,
    val timestamp: Long,
    val action: String,
    val title: String,
    val body: String,
    val tags: List<String>,
    val device: String,
    val isCurrent: Boolean,
    val superseded: Boolean,
)

/** Summary of a tombstoned note for the Deleted notes view (title/body from its last put). */
data class DeletedNoteSummary(
    val noteId: String,
    val title: String,
    val body: String,
    val tags: List<String>,
    val deletedAt: Long,
    val deleteOpId: String,
    val lastPutOpId: String?,
)

/** Builds the note history list (newest first) from the operations store. */
object NoteHistory {
    /** Builds a Deleted notes row from the tombstoned projection and its operation log. */
    fun deletedSummary(note: Note, ops: List<Operation>): DeletedNoteSummary {
        val lastPut = ops.filter { it.op == "put" }.maxWithOrNull { a, b -> Operation.compare(a, b) }
        return DeletedNoteSummary(
            noteId = note.id,
            title = lastPut?.title ?: "",
            body = lastPut?.body ?: "",
            tags = lastPut?.tags ?: emptyList(),
            deletedAt = note.updatedAt,
            deleteOpId = note.winOpId,
            lastPutOpId = lastPut?.opId,
        )
    }
    /** Saved put-only snapshots (newest first), retained for restore/preview compatibility. */
    fun versions(ops: List<Operation>): List<NoteVersion> {
        val seen = HashSet<String>()
        return ops
            .filter { it.op == "put" && seen.add(it.opId) }
            .sortedWith { a, b -> Operation.compare(b, a) }
            .map {
                NoteVersion(
                    opId = it.opId,
                    timestamp = it.ts,
                    title = it.title ?: "",
                    body = it.body ?: "",
                    tags = it.tags ?: emptyList(),
                    device = it.device,
                )
            }
    }

    /**
     * Full history entries (puts and deletes, including superseded/losing operations) ordered
     * newest-first by total order. The chronologically first put is `created`; later puts are
     * `edited`; deletes are `deleted`. `currentWinOpId` is the note projection's `win_op_id`.
     */
    fun entries(ops: List<Operation>, currentWinOpId: String?): List<NoteHistoryEntry> {
        val unique = LinkedHashMap<String, Operation>()
        for (op in ops) if (!unique.containsKey(op.opId)) unique[op.opId] = op
        val ascending = unique.values.sortedWith { a, b -> Operation.compare(a, b) }
        val firstPutId = ascending.firstOrNull { it.op == "put" }?.opId
        return ascending.reversed().map { op ->
            val isPut = op.op == "put"
            val action = when {
                !isPut -> "deleted"
                op.opId == firstPutId -> "created"
                else -> "edited"
            }
            val isCurrent = currentWinOpId != null && op.opId == currentWinOpId
            NoteHistoryEntry(
                opId = op.opId,
                opKind = op.op,
                timestamp = op.ts,
                action = action,
                title = if (isPut) (op.title ?: "") else "",
                body = if (isPut) (op.body ?: "") else "",
                tags = if (isPut) (op.tags ?: emptyList()) else emptyList(),
                device = op.device,
                isCurrent = isCurrent,
                superseded = !isCurrent,
            )
        }
    }

    /** The entry immediately preceding [opId] in total order (the next older revision), if any. */
    fun previousEntry(entries: List<NoteHistoryEntry>, opId: String): NoteHistoryEntry? {
        val idx = entries.indexOfFirst { it.opId == opId }
        if (idx < 0) return null
        return entries.getOrNull(idx + 1)
    }
}

data class Operation(
    val v: Int = 1,
    val op: String,
    val id: String,
    val title: String? = null,
    val body: String? = null,
    val tags: List<String>? = null,
    val createdAt: Long? = null,
    val updatedAt: Long? = null,
    val deletedAt: Long? = null,
    val device: String,
    val opId: String,
) {
    val ts: Long get() = if (op == "put") (updatedAt ?: 0L) else (deletedAt ?: 0L)
    val rank: Int get() = if (op == "delete") 1 else 0

    /** Canonical compact JSON, fixed field order (SYNC_SPEC section 4). */
    fun toJsonString(): String {
        return if (op == "put") {
            "{\"v\":$v,\"op\":\"put\",\"id\":${Json.escape(id)},\"title\":${Json.escape(title ?: "")},\"body\":${Json.escape(body ?: "")},\"tags\":${Json.stringArray(tags ?: emptyList())},\"created_at\":${createdAt ?: 0},\"updated_at\":${updatedAt ?: 0},\"device\":${Json.escape(device)},\"op_id\":${Json.escape(opId)}}"
        } else {
            "{\"v\":$v,\"op\":\"delete\",\"id\":${Json.escape(id)},\"deleted_at\":${deletedAt ?: 0},\"device\":${Json.escape(device)},\"op_id\":${Json.escape(opId)}}"
        }
    }

    companion object {
        private val NOTE_ID = Regex("^[0-9a-f]{8}-[0-9a-f]{4}-[0-9a-f]{4}-[0-9a-f]{4}-[0-9a-f]{12}$")
        private val OP_ID = Regex("^[0-9a-f]{16,64}$")

        fun compare(a: Operation, b: Operation): Int {
            if (a.ts != b.ts) return if (a.ts < b.ts) -1 else 1
            if (a.rank != b.rank) return if (a.rank < b.rank) -1 else 1
            val d = compareBytes(a.device.toByteArray(Charsets.UTF_8), b.device.toByteArray(Charsets.UTF_8))
            if (d != 0) return d
            return compareBytes(a.opId.toByteArray(Charsets.UTF_8), b.opId.toByteArray(Charsets.UTF_8))
        }

        fun compareBytes(a: ByteArray, b: ByteArray): Int {
            val n = minOf(a.size, b.size)
            for (i in 0 until n) {
                val x = a[i].toInt() and 0xff
                val y = b[i].toInt() and 0xff
                if (x != y) return if (x < y) -1 else 1
            }
            return when {
                a.size < b.size -> -1
                a.size > b.size -> 1
                else -> 0
            }
        }

        fun parse(json: String): Operation {
            val obj: JsonObject = try {
                KJ.parseToJsonElement(json).jsonObject
            } catch (e: Exception) {
                throw IllegalArgumentException("not a JSON object")
            }
            fun str(k: String): String? = (obj[k] as? JsonPrimitive)?.takeIf { it.isString }?.content
            fun num(k: String): Long? = (obj[k] as? JsonPrimitive)?.longOrNull
            val v = num("v") ?: throw IllegalArgumentException("bad v")
            if (v != 1L) throw IllegalArgumentException("bad v")
            val op = str("op") ?: throw IllegalArgumentException("bad op")
            if (op != "put" && op != "delete") throw IllegalArgumentException("bad op")
            val id = str("id") ?: throw IllegalArgumentException("bad id")
            if (!NOTE_ID.matches(id)) throw IllegalArgumentException("bad id")
            val device = str("device") ?: throw IllegalArgumentException("bad device")
            if (device.isEmpty() || device.length > 64) throw IllegalArgumentException("bad device")
            val opId = str("op_id") ?: throw IllegalArgumentException("bad op_id")
            if (!OP_ID.matches(opId)) throw IllegalArgumentException("bad op_id")
            if (op == "put") {
                val title = str("title") ?: throw IllegalArgumentException("missing title")
                val body = str("body") ?: throw IllegalArgumentException("missing body")
                val tagsEl = obj["tags"] as? JsonArray ?: throw IllegalArgumentException("missing tags")
                val tags = tagsEl.map { (it as? JsonPrimitive)?.takeIf { p -> p.isString }?.content ?: throw IllegalArgumentException("bad tag") }
                val createdAt = num("created_at") ?: throw IllegalArgumentException("bad created_at")
                val updatedAt = num("updated_at") ?: throw IllegalArgumentException("bad updated_at")
                if (createdAt <= 0 || updatedAt <= 0) throw IllegalArgumentException("bad timestamps")
                return Operation(v = 1, op = "put", id = id, title = title, body = body, tags = tags, createdAt = createdAt, updatedAt = updatedAt, device = device, opId = opId)
            } else {
                val deletedAt = num("deleted_at") ?: throw IllegalArgumentException("bad deleted_at")
                if (deletedAt <= 0) throw IllegalArgumentException("bad deleted_at")
                return Operation(v = 1, op = "delete", id = id, deletedAt = deletedAt, device = device, opId = opId)
            }
        }

        fun isValidNoteId(id: String): Boolean = NOTE_ID.matches(id)
        fun isValidOpId(id: String): Boolean = OP_ID.matches(id)

        fun randomUUID(): String = UUID.randomUUID().toString().lowercase()
        fun randomOpId(): String = Hex.encode(Hex.randomBytes(16))
    }
}
