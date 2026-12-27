package city.markdown.core

import kotlinx.coroutines.Dispatchers
import kotlinx.coroutines.async
import kotlinx.coroutines.awaitAll
import kotlinx.coroutines.coroutineScope
import kotlinx.coroutines.withContext
import java.util.UUID

object SyncSettings {
    val defaultRelays = listOf("wss://nostr.middling.mydns.jp", "wss://relay.ditto.pub", "wss://relay.coinos.io", "wss://nostr.data.haus", "wss://relay.satlantis.io", "wss://relay.ru.ac.th", "wss://relay.carlismo.mx", "wss://nostr.hifish.org", "wss://relay.grunq.com", "wss://relay.notoshi.win")
}

data class RelayStatus(
    val relay: String,
    val publishAttempts: Int = 0,
    val publishSuccesses: Int = 0,
    val publishErrors: List<String> = emptyList(),
    val fetchOk: Boolean = false,
    val fetchedEvents: Int = 0,
    val fetchError: String? = null,
) {
    /** True when the relay acknowledged at least one publish or completed a fetch. */
    val reachable: Boolean get() = fetchOk || publishSuccesses > 0
    /** True when any publish or fetch attempt failed on this relay. */
    val hasFailures: Boolean get() = fetchError != null || publishErrors.isNotEmpty()
}

data class SyncSummary(
    val startedAt: Long,
    val finishedAt: Long,
    val published: Int,
    val pendingRemaining: Int,
    val fetchedEvents: Int,
    val appliedOps: Int,
    /** Titles of notes whose tombstone lost to a newer put during this sync (newer edit wins). */
    val resurrectedTitles: List<String> = emptyList(),
    val duplicates: Int,
    val invalid: Int,
    val relays: List<RelayStatus>,
) {
    /** Number of relays that acknowledged a publish or completed a fetch during this sync. */
    val reachableRelayCount: Int get() = relays.count { it.reachable }
    /** True when every configured relay was unreachable in this sync. */
    val allRelaysFailed: Boolean get() = relays.isNotEmpty() && reachableRelayCount == 0
}

sealed class IngestOutcome {
    /** [resurrected] is true when an applied put replaced a local tombstone (a newer edit won). */
    data class Applied(val noteId: String, val op: String, val resurrected: Boolean = false) : IngestOutcome()
    object Duplicate : IngestOutcome()
    data class Invalid(val error: String) : IngestOutcome()
}

class SyncEngine(
    val store: NoteStore,
    identityPriv: ByteArray,
    var now: () -> Long = { System.currentTimeMillis() },
) {
    var identityPriv: ByteArray = identityPriv
        private set
    val deviceId: String
    var relayURLs: List<String> = SyncSettings.defaultRelays
        private set

    init {
        require(Crypto.isValidPrivateKey(identityPriv)) { "invalid identity private key" }
        val existingDevice = store.getSetting("device_id")
        if (existingDevice != null && existingDevice.isNotEmpty()) {
            deviceId = existingDevice
        } else {
            deviceId = UUID.randomUUID().toString().lowercase()
            store.setSetting("device_id", deviceId)
        }
        val rawRelays = store.getSetting("relays")
        var stored: List<String> = emptyList()
        if (rawRelays != null) {
            val parsed = try {
                (kotlinx.serialization.json.Json.parseToJsonElement(rawRelays) as kotlinx.serialization.json.JsonArray)
                    .map { (it as kotlinx.serialization.json.JsonPrimitive).content }
            } catch (e: Exception) {
                emptyList()
            }
            stored = parsed.map { it.trim() }.filter { isValidRelayUrl(it) }.distinct()
        }
        if (stored.isEmpty()) {
            relayURLs = SyncSettings.defaultRelays
            store.setSetting("relays", Json.stringArray(SyncSettings.defaultRelays))
        } else {
            relayURLs = stored
            store.setSetting("relays", Json.stringArray(stored))
        }
    }

    val identityPubHex: String get() = Hex.encode(Crypto.pubkeyXOnly(identityPriv))
    val npub: String get() = Bech32.encode("npub", Crypto.pubkeyXOnly(identityPriv))
    val nsec: String get() = Bech32.encode("nsec", identityPriv)

    fun importIdentity(source: String) {
        val key = parseIdentity(source)
        identityPriv = key
        store.setSetting("identity_nsec", Hex.encode(key))
    }

    /**
     * Validates and persists the relay list. Invalid URLs are rejected with an error instead of
     * being silently dropped, an empty list is rejected, and duplicates are removed.
     */
    fun setRelays(urls: List<String>) {
        val invalid = ArrayList<String>()
        val cleaned = ArrayList<String>()
        val seen = LinkedHashSet<String>()
        for (raw in urls) {
            val s = raw.trim()
            if (s.isEmpty()) continue
            if (isValidRelayUrl(s)) {
                if (seen.add(s)) cleaned.add(s)
            } else {
                invalid.add(s)
            }
        }
        if (invalid.isNotEmpty()) {
            throw IllegalArgumentException("invalid relay URL(s): " + invalid.joinToString(", ") + ". Expected ws:// or wss:// URLs with a host.")
        }
        if (cleaned.isEmpty()) throw IllegalArgumentException("at least one relay URL is required")
        relayURLs = cleaned
        store.setSetting("relays", Json.stringArray(cleaned))
    }

    private fun persistLocal(op: Operation) {
        val (rumor, _) = GiftWrap.makeRumor(op, identityPubHex)
        val rumorId = rumor.id ?: throw IllegalStateException("rumor id failed")
        val t = now()
        val wrap = GiftWrap.createWrap(op, identityPriv, identityPubHex, t)
        store.storeLocalOperation(op, rumorId, wrap, wrap.signedJson(), t)
    }

    fun createNote(title: String, body: String, tags: List<String> = emptyList()): Note {
        val t = now()
        val op = Operation(v = 1, op = "put", id = Operation.randomUUID(), title = title, body = body, tags = tags, createdAt = t, updatedAt = t, device = deviceId, opId = Operation.randomOpId())
        persistLocal(op)
        return store.getNote(op.id)!!
    }

    fun updateNote(id: String, title: String, body: String, tags: List<String>): Note {
        val existing = store.getNote(id)?.takeIf { !it.deleted } ?: throw IllegalArgumentException("note not found: $id")
        val t = maxOf(now(), existing.winTs + 1)
        val op = Operation(v = 1, op = "put", id = id, title = title, body = body, tags = tags, createdAt = existing.createdAt, updatedAt = t, device = deviceId, opId = Operation.randomOpId())
        persistLocal(op)
        return store.getNote(id)!!
    }

    fun deleteNote(id: String): Boolean {
        val existing = store.getNote(id)?.takeIf { !it.deleted } ?: return false
        val t = maxOf(now(), existing.winTs + 1)
        val op = Operation(v = 1, op = "delete", id = id, deletedAt = t, device = deviceId, opId = Operation.randomOpId())
        persistLocal(op)
        return true
    }

    fun listNotes(): List<Note> = store.listNotes()
    fun searchNotes(q: String): List<Note> = store.searchNotes(q)

    fun ingest(wrap: NostrEvent): IngestOutcome {
        val wid = wrap.id ?: return IngestOutcome.Invalid("event without id")
        if (store.isProcessed(wid)) return IngestOutcome.Duplicate
        return try {
            val opened = GiftWrap.open(wrap, identityPriv)
            val prior = store.getNote(opened.op.id)
            val inserted = store.applyOperation(opened.op, opened.rumorId)
            store.markProcessed(wid, now())
            if (inserted) {
                var resurrected = false
                if (opened.op.op == "put" && prior?.deleted == true) {
                    val after = store.getNote(opened.op.id)
                    resurrected = after != null && !after.deleted
                }
                IngestOutcome.Applied(opened.op.id, opened.op.op, resurrected)
            } else IngestOutcome.Duplicate
        } catch (e: Exception) {
            store.markProcessed(wid, now())
            IngestOutcome.Invalid(e.message ?: e.javaClass.simpleName)
        }
    }

    fun ingest(wrapJson: String): IngestOutcome {
        val ev = NostrEvent.parse(wrapJson) ?: return IngestOutcome.Invalid("bad event json")
        return ingest(ev)
    }

    /** Decodes the persisted last-sync summary, or null when none exists / the JSON is corrupt. */
    fun loadLastSync(): SyncSummary? = SyncStatusJson.parseSyncSummary(store.getSetting(lastSyncSettingKey))

    private fun saveLastSync(summary: SyncSummary) {
        store.setSetting(lastSyncSettingKey, SyncStatusJson.toJson(summary))
    }

    suspend fun sync(client: RelayTransport = RelayClient()): SyncSummary = withContext(Dispatchers.IO) {
        val started = now()
        val relays = relayURLs
        val statusMap = java.util.concurrent.ConcurrentHashMap<String, RelayStatus>()
        relays.forEach { statusMap[it] = RelayStatus(it) }
        var published = 0
        var duplicates = 0
        var applied = 0
        var invalid = 0
        val resurrectedTitles = ArrayList<String>()

        // Phase 1: publish pending wraps to every relay
        val pending = store.pendingOutbox()
        for (entry in pending) {
            var acked = false
            for (relay in relays) {
                val cur = statusMap[relay]!!
                statusMap[relay] = cur.copy(publishAttempts = cur.publishAttempts + 1)
                try {
                    client.publish(entry.wrapJson, relay)
                    val c2 = statusMap[relay]!!
                    statusMap[relay] = c2.copy(publishSuccesses = c2.publishSuccesses + 1)
                    acked = true
                } catch (e: Exception) {
                    val c2 = statusMap[relay]!!
                    val err = "${entry.wrapEventId.take(12)}…: ${e.message ?: e.javaClass.simpleName}"
                    if (c2.publishErrors.size < 5) statusMap[relay] = c2.copy(publishErrors = c2.publishErrors + err)
                }
            }
            if (acked) {
                store.markPublished(entry.wrapEventId)
                published += 1
            }
        }

        // Phase 2: fetch wraps concurrently from all relays
        val filter = "{\"kinds\":[1059],\"#p\":[\"$identityPubHex\"],\"limit\":5000}"
        val results: List<Pair<String, Result<List<String>>>> = coroutineScope {
            relays.map { relay ->
                async(Dispatchers.IO) {
                    relay to try {
                        Result.success(client.fetch(filter, relay))
                    } catch (e: Exception) {
                        Result.failure(e)
                    }
                }
            }.awaitAll()
        }
        val allEvents = ArrayList<String>()
        for ((relay, res) in results) {
            val cur = statusMap[relay]!!
            res.onSuccess { evs ->
                statusMap[relay] = cur.copy(fetchOk = true, fetchedEvents = evs.size)
                allEvents.addAll(evs)
            }.onFailure { e ->
                statusMap[relay] = cur.copy(fetchError = e.message ?: e.javaClass.simpleName)
            }
        }

        // Dedupe across relays and ingest
        val seen = HashSet<String>()
        for (json in allEvents) {
            val wrap = NostrEvent.parse(json) ?: continue
            val wid = wrap.id ?: continue
            if (!seen.add(wid)) continue
            when (val outcome = ingest(wrap)) {
                is IngestOutcome.Applied -> {
                    applied += 1
                    if (outcome.resurrected) {
                        val title = store.getNote(outcome.noteId)?.title?.ifEmpty { null } ?: "(Untitled)"
                        resurrectedTitles.add(title)
                    }
                }
                is IngestOutcome.Duplicate -> duplicates += 1
                is IngestOutcome.Invalid -> invalid += 1
            }
        }
        val finished = now()
        val summary = SyncSummary(
            startedAt = started,
            finishedAt = finished,
            published = published,
            pendingRemaining = store.outboxPendingCount(),
            fetchedEvents = seen.size,
            appliedOps = applied,
            resurrectedTitles = resurrectedTitles,
            duplicates = duplicates,
            invalid = invalid,
            relays = relays.map { statusMap[it]!! },
        )
        saveLastSync(summary)
        summary
    }

    companion object {
        /** Settings key holding the last completed sync summary as JSON (persists across relaunches). */
        const val lastSyncSettingKey = "last_sync"

        /** A relay URL must be a ws:// or wss:// URL with a non-empty host and no whitespace. */
        fun isValidRelayUrl(raw: String): Boolean {
            val s = raw.trim()
            if (s.isEmpty() || s.any { it.isWhitespace() }) return false
            return try {
                val uri = java.net.URI(s)
                val scheme = uri.scheme?.lowercase()
                (scheme == "ws" || scheme == "wss") && !uri.host.isNullOrEmpty()
            } catch (e: Exception) {
                false
            }
        }

        /** Validates and parses an identity private key (64-char hex or bech32 nsec). */
        fun parseIdentity(source: String): ByteArray {
            val trimmed = source.trim()
            var priv = Hex.decode(trimmed)?.takeIf { it.size == 32 }
            if (priv == null) {
                val decoded = Bech32.decode(trimmed)
                if (decoded != null && decoded.first == "nsec" && decoded.second.size == 32) priv = decoded.second
            }
            if (priv == null || !Crypto.isValidPrivateKey(priv)) {
                throw IllegalArgumentException("expected a 64-char hex secret key or an nsec1... bech32 key")
            }
            return priv
        }

        fun newIdentity(): ByteArray {
            var priv = Hex.randomBytes(32)
            while (!Crypto.isValidPrivateKey(priv)) priv = Hex.randomBytes(32)
            return priv
        }

        fun loadOrCreateIdentity(store: NoteStore): ByteArray {
            val hex = store.getSetting("identity_nsec")
            if (hex != null) {
                val priv = Hex.decode(hex)
                if (priv != null && priv.size == 32 && Crypto.isValidPrivateKey(priv)) return priv
            }
            val priv = newIdentity()
            store.setSetting("identity_nsec", Hex.encode(priv))
            return priv
        }
    }
}
