package city.markdown.core

import kotlinx.coroutines.Dispatchers
import kotlinx.coroutines.async
import kotlinx.coroutines.awaitAll
import kotlinx.coroutines.coroutineScope
import kotlinx.coroutines.withContext
import kotlinx.serialization.json.Json as KJ
import kotlinx.serialization.json.JsonArray
import kotlinx.serialization.json.JsonObject
import kotlinx.serialization.json.JsonPrimitive
import kotlinx.serialization.json.contentOrNull
import kotlinx.serialization.json.intOrNull
import kotlinx.serialization.json.longOrNull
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
    /** Relays replaced by NIP-66 discovery during this sync (old -> new); absent when none. */
    val replacedRelays: List<RelayReplacement>? = null,
    /** Newly applied mc2 sidecars (metadata only; never note ops). */
    val appliedMeta: Int = 0,
    /** Newly stored/updated mc3 client-state records (never note ops). */
    val appliedClientStates: Int = 0,
) {
    /** Number of relays that acknowledged a publish or completed a fetch during this sync. */
    val reachableRelayCount: Int get() = relays.count { it.reachable }
    /** True when every configured relay was unreachable in this sync. */
    val allRelaysFailed: Boolean get() = relays.isNotEmpty() && reachableRelayCount == 0
}

sealed class IngestOutcome {
    /** [resurrected] is true when an applied put replaced a local tombstone (a newer edit won). */
    data class Applied(val noteId: String, val op: String, val resurrected: Boolean = false) : IngestOutcome()
    /** A valid mc2 sidecar was stored (advisory metadata only; notes unchanged). */
    data class AppliedMeta(val noteId: String, val opId: String) : IngestOutcome()
    /** A valid mc3 client-state record was stored/updated in the device roster. */
    data class AppliedClientState(val deviceId: String) : IngestOutcome()
    object Duplicate : IngestOutcome()
    /** A decrypted, authenticated rumor with a missing/unknown v-tag: deferred, NOT marked processed. */
    data class Unsupported(val version: String?) : IngestOutcome()
    data class Invalid(val error: String) : IngestOutcome()
}

class SyncEngine(
    val store: NoteStore,
    identityPriv: ByteArray,
    val discoveryConfig: RelayDiscoveryConfig = RelayDiscoveryConfig(),
    val allowLoopbackBlossom: Boolean = false,
    var now: () -> Long = { System.currentTimeMillis() },
) {
    var identityPriv: ByteArray = identityPriv
        private set
    val deviceId: String
    var relayEntries: List<RelayEntry> = emptyList()
        private set
    val relayURLs: List<String> get() = relayEntries.map { it.url }
    val relayText: String get() = relayEntries.joinToString("\n") { it.spec }
    private val relayHealth = HashMap<String, RelayHealth>()

    val relayListDirty: Boolean get() = store.getSetting(relayListDirtyKey) == "1"

    val mediaListDirty: Boolean get() = store.getSetting(mediaListDirtyKey) == "1"
    val mediaListLastSyncedAt: Long? get() = store.getSetting(mediaListLastSyncedAtKey)?.toLongOrNull()?.takeIf { it > 0 }

    init {
        require(Crypto.isValidPrivateKey(identityPriv)) { "invalid identity private key" }
        val existingDevice = store.getSetting("device_id")
        if (existingDevice != null && existingDevice.isNotEmpty()) {
            deviceId = existingDevice
        } else {
            deviceId = UUID.randomUUID().toString().lowercase()
            store.setSetting("device_id", deviceId)
        }

        // Per-device client-state sequence keys (Agent Tooling Spec §4.3): migrate a legacy
        // single host sequence key to the host device key when the host key is absent.
        val hostSeqKey = clientStateSeqKey(deviceId)
        val legacySeq = store.getSetting(legacyClientStateSeqKey)
        if (store.getSetting(hostSeqKey) == null && legacySeq != null) {
            store.setSetting(hostSeqKey, legacySeq)
        }

        // URLs stay in the legacy relays array; optional NIP-65 read/write roles live in relay_entries.
        val storedURLs = ArrayList<String>()
        val seenKeys = HashSet<String>()
        for (r in parseStringArray(store.getSetting("relays"))) {
            val s = r.trim()
            if (RelayDirectory.isValidRelayURL(s) && seenKeys.add(RelayDirectory.normalizeRelayURL(s))) storedURLs.add(s)
        }
        val roleByKey = HashMap<String, Pair<Boolean, Boolean>>()
        for (spec in parseStringArray(store.getSetting(relayEntriesSettingKey))) {
            val e = try { RelayDirectory.parseEntrySpec(spec) } catch (ex: Exception) { null }
            if (e != null) roleByKey[RelayDirectory.normalizeRelayURL(e.url)] = Pair(e.read, e.write)
        }
        val loadedEntries: List<RelayEntry>
        val resetToDefaults: Boolean
        if (storedURLs.isEmpty()) {
            loadedEntries = RelayDirectory.entries(SyncSettings.defaultRelays)
            resetToDefaults = true
        } else {
            val partial = storedURLs.map { url ->
                val roles = roleByKey[RelayDirectory.normalizeRelayURL(url)] ?: Pair(true, true)
                RelayEntry(url, roles.first, roles.second)
            }
            loadedEntries = if (partial.none { it.write }) partial.map { it.copy(read = true, write = true) } else partial
            resetToDefaults = false
        }
        relayEntries = loadedEntries
        val sanitized = Json.stringArray(loadedEntries.map { it.url })
        val entrySpecs = Json.stringArray(loadedEntries.map { it.spec })
        if (resetToDefaults) {
            store.setSetting("relays", sanitized)
            store.setSetting(relayEntriesSettingKey, entrySpecs)
        } else {
            if (store.getSetting("relays") != sanitized) store.setSetting("relays", sanitized)
            if (store.getSetting(relayEntriesSettingKey) != entrySpecs) store.setSetting(relayEntriesSettingKey, entrySpecs)
        }

        // First run, legacy upgrade and relay reset advertise the shared list via NIP-65 on the next sync.
        val existingDirty = store.getSetting(relayListDirtyKey)
        if (existingDirty == null || resetToDefaults) {
            store.setSetting(relayListDirtyKey, "1")
            store.setSetting(relayListUpdatedAtKey, now().toString())
            store.setSetting(relayListPendingEventKey, "")
        } else if (existingDirty == "1") {
            if (store.getSetting(relayListUpdatedAtKey) == null) {
                store.setSetting(relayListUpdatedAtKey, now().toString())
            }
        }
        loadHealth()

        // mc2 upgrade repair: clear processed wraps once so sidecars poisoned by legacy mc1 clients
        // re-ingest on the next sync (idempotent for notes; see MC2_SIDECAR_SPEC.md §7.1).
        if (store.getSetting(rescanSettingKey) == null) {
            store.clearProcessedEvents()
            store.setSetting(rescanSettingKey, "1")
        }

        // mc3 upgrade repair: clear processed wraps once more so previously skipped mc3 records
        // (poisoned processed rows from older builds) ingest on the next sync. Idempotent.
        if (store.getSetting(clientStateRescanSettingKey) == null) {
            store.clearProcessedEvents()
            store.setSetting(clientStateRescanSettingKey, "1")
        }
    }

    private fun parseStringArray(raw: String?): List<String> {
        if (raw == null) return emptyList()
        return try {
            (KJ.parseToJsonElement(raw) as JsonArray).mapNotNull { (it as? JsonPrimitive)?.takeIf { p -> p.isString }?.content }
        } catch (e: Exception) {
            emptyList()
        }
    }

    private fun settingLong(key: String): Long = store.getSetting(key)?.toLongOrNull() ?: 0L
    private fun settingString(key: String): String? = store.getSetting(key)

    val identityPubHex: String get() = Hex.encode(Crypto.pubkeyXOnly(identityPriv))
    val npub: String get() = Bech32.encode("npub", Crypto.pubkeyXOnly(identityPriv))
    val nsec: String get() = Bech32.encode("nsec", identityPriv)

    fun importIdentity(source: String) {
        val key = parseIdentity(source)
        identityPriv = key
        store.setSetting("identity_nsec", Hex.encode(key))
    }

    /** Imports an identity scanned from a pairing QR payload, applying relay hints when present. */
    fun importIdentityFromQR(raw: String): IdentityQRContent {
        val content = IdentityQR.parse(raw)
        identityPriv = content.privKey
        store.setSetting("identity_nsec", Hex.encode(content.privKey))
        if (content.relays.isNotEmpty()) {
            setRelayEntries(content.relays, markListDirty = true)
        }
        return content
    }

    /** Versioned QR payload for the current identity and configured relay list. */
    fun identityQRPayload(): String = IdentityQR.encode(relayEntries, nsec)

    // MARK: relays

    fun relayHealthFor(url: String): RelayHealth? = relayHealth[RelayDirectory.normalizeRelayURL(url)]

    private fun persistEntries(entries: List<RelayEntry>) {
        store.setSetting("relays", Json.stringArray(entries.map { it.url }))
        store.setSetting(relayEntriesSettingKey, Json.stringArray(entries.map { it.spec }))
    }

    private fun markRelayListDirty() {
        store.setSetting(relayListDirtyKey, "1")
        store.setSetting(relayListUpdatedAtKey, now().toString())
        store.setSetting(relayListPendingEventKey, "")
    }

    /** Validates and persists relay entries with inbox/outbox roles. */
    fun setRelayEntries(rawEntries: List<RelayEntry>, markListDirty: Boolean = true) {
        val cleaned = RelayDirectory.normalizeEntries(rawEntries)
        relayEntries = cleaned
        persistEntries(cleaned)
        pruneHealth()
        saveHealth()
        if (markListDirty) markRelayListDirty()
    }

    /**
     * Validates and persists the relay list (all entries read+write). Invalid URLs are rejected with
     * an error instead of being silently dropped, an empty list is rejected, and duplicates are removed.
     */
    fun setRelays(urls: List<String>) {
        val invalid = ArrayList<String>()
        val cleaned = ArrayList<String>()
        val seen = HashSet<String>()
        for (raw in urls) {
            val s = raw.trim()
            if (s.isEmpty()) continue
            if (isValidRelayUrl(s)) {
                if (seen.add(RelayDirectory.normalizeRelayURL(s))) cleaned.add(s)
            } else {
                invalid.add(s)
            }
        }
        if (invalid.isNotEmpty()) {
            throw IllegalArgumentException("invalid relay URL(s): " + invalid.joinToString(", ") + ". Expected ws:// or wss:// URLs with a host.")
        }
        if (cleaned.isEmpty()) throw IllegalArgumentException("at least one relay URL is required")
        setRelayEntries(RelayDirectory.entries(cleaned), markListDirty = true)
    }

    /** Parses the settings text editor (one relay per line/comma; optional read/write role suffix). */
    fun setRelayText(text: String) {
        setRelayEntries(RelayDirectory.parseRelayLines(text), markListDirty = true)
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
    fun listDeletedNotes(): List<Note> = store.listDeletedNotes()
    fun searchNotes(q: String): List<Note> = store.searchNotes(q)

    /** Resurrects a deleted note from a historical put snapshot, preserving created_at. */
    fun resurrectNote(id: String, sourceOpId: String): Note {
        val existing = store.getNote(id) ?: throw IllegalArgumentException("note not found: $id")
        if (!existing.deleted) throw IllegalArgumentException("note is not deleted: $id")
        val src = store.allOps(id).firstOrNull { it.opId == sourceOpId && it.op == "put" }
            ?: throw IllegalArgumentException("version not found: $sourceOpId")
        val t = maxOf(now(), existing.winTs + 1)
        val op = Operation(
            v = 1, op = "put", id = id,
            title = src.title ?: "", body = src.body ?: "", tags = src.tags ?: emptyList(),
            createdAt = src.createdAt ?: existing.createdAt, updatedAt = t,
            device = deviceId, opId = Operation.randomOpId(),
        )
        persistLocal(op)
        return store.getNote(id)!!
    }

    // MARK: mc3 client-state roster, readiness and gate

    fun currentCapabilities(): List<String> = ClientState.CURRENT_CAPABILITIES

    fun buildOwnClientState(
        seq: Long,
        updatedAt: Long = now(),
        lastSyncedAt: Long = updatedAt,
        frontier: ClientFrontier = localFrontier(),
    ): ClientState = ClientState(
        device = deviceId,
        platform = BuildInfo.PLATFORM,
        build = BuildInfo.current,
        capabilities = currentCapabilities(),
        seq = seq,
        updatedAt = updatedAt,
        lastSyncedAt = lastSyncedAt,
        frontier = frontier,
    )

    /** Local applied-op frontier from the operation log (mc2 sidecars are never in ops). */
    fun localFrontier(): ClientFrontier = ClientFrontier(store.frontierOps())

    fun forgottenDevices(): Set<String> {
        val raw = store.getSetting(forgottenDevicesKey) ?: return emptySet()
        return parseStringArray(raw).filter { it.isNotEmpty() }.toSet()
    }

    private fun persistForgotten(devices: Set<String>) {
        store.setSetting(forgottenDevicesKey, Json.stringArray(devices.sorted()))
    }

    /** Local exclusion of a stale/old device (does not delete its record or touch notes). */
    fun forgetDevice(deviceId: String) {
        if (deviceId == this.deviceId) throw IllegalArgumentException("the current device cannot be forgotten")
        val next = forgottenDevices() + deviceId
        persistForgotten(next)
    }

    fun unforgetDevice(deviceId: String) {
        val next = forgottenDevices() - deviceId
        persistForgotten(next)
    }

    /** Ingests/merges a validated client-state record into the local roster. */
    fun mergeClientState(state: ClientState, rumorId: String): Boolean = store.applyClientState(state, rumorId)

    /**
     * Evaluates the readiness/caught-up gate for a feature id. Fail-closed: requires a fresh
     * successful sync, and every known non-forgotten device ready and caught up.
     */
    fun evaluateGate(featureId: String): ClientGateResult {
        val summary = loadLastSync()
        val freshSync = summary != null && summary.relays.any { it.fetchOk }
        val local = localFrontier()
        val records = store.listClientStates()
        return ClientStateRules.evaluate(
            featureId = featureId,
            ownDeviceId = deviceId,
            nowMs = now(),
            freshSync = freshSync,
            localFrontier = local,
            records = records,
            authorDevices = local.ops.keys,
            forgotten = forgottenDevices(),
        )
    }

    fun clientRoster(featureId: String = "mc2"): ClientGateResult = evaluateGate(featureId)

    // MARK: mc2 sidecar publishing gate and local generation

    /** Publication gate (MC2_SIDECAR_SPEC §7.1, CLIENT_STATE_SPEC §3): default off; enabling requires the computed gate. */
    val metaSharingEnabled: Boolean get() = store.getSetting(metaSharingSettingKey) == "1"

    fun setMetaSharing(enabled: Boolean) {
        if (enabled) {
            val gate = evaluateGate("mc2")
            if (!gate.allowed) {
                throw IllegalArgumentException("Cannot enable Note Summary Sidecar sharing: " + ClientStateRules.blockerSummary(gate))
            }
        }
        store.setSetting(metaSharingSettingKey, if (enabled) "1" else "0")
    }

    /**
     * Explicit user-triggered sidecar generation for the current note revision. Normalizes inputs,
     * stores the sidecar locally and queues exactly one signed wrap for the next sync.
     */
    fun publishSidecar(noteId: String, summary: String, keywords: List<String>, model: String, generatedAt: Long? = null): Sidecar {
        if (!metaSharingEnabled) {
            throw IllegalArgumentException("Sharing AI summaries is off. Enable it in Settings once the Note Summary Sidecar device gate passes.")
        }
        val gate = evaluateGate("mc2")
        if (!gate.allowed) {
            throw IllegalArgumentException("AI metadata sharing is blocked: " + ClientStateRules.blockerSummary(gate))
        }
        val note = store.getNote(noteId)?.takeIf { !it.deleted } ?: throw IllegalArgumentException("note not found: $noteId")
        val normSummary = Sidecar.normalizeSummary(summary)
        val normKeywords = Sidecar.normalizeKeywords(keywords)
        val normModel = Sidecar.normalizeModel(model)
        val hash = Sidecar.contentHash(note)
        var t = generatedAt ?: now()
        val latest = store.latestSidecarGeneratedAt(noteId, hash)
        if (latest != null && t <= latest) t = latest + 1
        val sidecar = Sidecar(
            id = noteId,
            contentHash = hash,
            summary = normSummary,
            keywords = normKeywords,
            model = normModel,
            generatedAt = t,
            device = deviceId,
            opId = Operation.randomOpId(),
        )
        val (rumor, _) = GiftWrap.makeSidecarRumor(sidecar, identityPubHex)
        val rumorId = rumor.id ?: throw IllegalStateException("rumor id failed")
        val stamp = now()
        val wrap = GiftWrap.createSidecarWrap(sidecar, identityPriv, identityPubHex, stamp)
        store.storeLocalSidecar(sidecar, rumorId, wrap, wrap.signedJson(), stamp)
        return sidecar
    }

    /** Manual repair action: clears processed wrap ids so the next sync re-ingests relay history. */
    fun rescanHistory() {
        store.clearProcessedEvents()
        store.setSetting(rescanSettingKey, "1")
        store.setSetting(clientStateRescanSettingKey, "1")
    }

    fun ingest(wrap: NostrEvent): IngestOutcome {
        val wid = wrap.id ?: return IngestOutcome.Invalid("event without id")
        if (store.isProcessed(wid)) return IngestOutcome.Duplicate
        return try {
            when (val opened = GiftWrap.open(wrap, identityPriv)) {
                is OpenedWrap.Unsupported -> IngestOutcome.Unsupported(opened.version)
                is OpenedWrap.OpenedOperation -> {
                    val op = opened.op
                    val prior = store.getNote(op.id)
                    val inserted = store.applyOperation(op, opened.rumorId)
                    store.markProcessed(wid, now())
                    if (inserted) {
                        var resurrected = false
                        if (op.op == "put" && prior?.deleted == true) {
                            val after = store.getNote(op.id)
                            resurrected = after != null && !after.deleted
                        }
                        IngestOutcome.Applied(op.id, op.op, resurrected)
                    } else IngestOutcome.Duplicate
                }
                is OpenedWrap.OpenedSidecar -> {
                    val sidecar = opened.sidecar
                    val inserted = store.applySidecar(sidecar, opened.rumorId)
                    store.markProcessed(wid, now())
                    if (inserted) IngestOutcome.AppliedMeta(sidecar.id, sidecar.opId) else IngestOutcome.Duplicate
                }
                is OpenedWrap.OpenedClientState -> {
                    val state = opened.state
                    val changed = store.applyClientState(state, opened.rumorId)
                    store.markProcessed(wid, now())
                    if (changed) IngestOutcome.AppliedClientState(state.device) else IngestOutcome.Duplicate
                }
            }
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

    // MARK: health

    private fun loadHealth() {
        val loaded = HashMap<String, RelayHealth>()
        val raw = settingString(relayHealthKey)
        if (raw != null) {
            try {
                val arr = KJ.parseToJsonElement(raw) as? JsonArray
                if (arr != null) {
                    for (el in arr) {
                        val obj = el as? JsonObject ?: continue
                        val url = (obj["url"] as? JsonPrimitive)?.contentOrNull ?: continue
                        val key = RelayDirectory.normalizeRelayURL(url)
                        fun num(name: String): Long? = (obj[name] as? JsonPrimitive)?.longOrNull
                        loaded[key] = RelayHealth(
                            url = key,
                            consecutiveFailures = (obj["consecutiveFailures"] as? JsonPrimitive)?.intOrNull ?: 0,
                            firstFailureAt = num("firstFailureAt"),
                            lastFailureAt = num("lastFailureAt"),
                            lastSuccessAt = num("lastSuccessAt"),
                        )
                    }
                }
            } catch (e: Exception) {
                // Corrupt health JSON is ignored and rebuilt from future syncs.
            }
        }
        relayHealth.clear()
        relayHealth.putAll(loaded)
        pruneHealth()
        saveHealth()
    }

    private fun pruneHealth() {
        val keys = relayEntries.map { RelayDirectory.normalizeRelayURL(it.url) }.toSet()
        relayHealth.keys.retainAll(keys)
    }

    private fun saveHealth() {
        val keys = relayEntries.map { RelayDirectory.normalizeRelayURL(it.url) }.toSet()
        val parts = relayHealth.keys.sorted().filter { it in keys }.mapNotNull { key ->
            val h = relayHealth[key] ?: return@mapNotNull null
            "{\"url\":${Json.escape(key)},\"consecutiveFailures\":${h.consecutiveFailures}," +
                "\"firstFailureAt\":${h.firstFailureAt ?: "null"}," +
                "\"lastFailureAt\":${h.lastFailureAt ?: "null"}," +
                "\"lastSuccessAt\":${h.lastSuccessAt ?: "null"}}"
        }
        store.setSetting(relayHealthKey, "[" + parts.joinToString(",") + "]")
    }

    private fun updateRelayHealth(statuses: List<RelayStatus>, nowMs: Long) {
        val total = statuses.size
        if (total == 0) return
        val healthyCount = statuses.count { it.reachable }
        val unreachableCount = total - healthyCount
        val minHealthy = when {
            total <= 2 -> 1
            total == 3 -> 2
            else -> maxOf(3, (total * 2 + 2) / 3)
        }
        // Network-wide/partial outages must not count as individual relay failures.
        val countFailures = unreachableCount > 0 && healthyCount >= minHealthy
        for (status in statuses) {
            val key = RelayDirectory.normalizeRelayURL(status.relay)
            var h = relayHealth[key] ?: RelayHealth(url = key)
            if (status.reachable) {
                h = h.copy(consecutiveFailures = 0, firstFailureAt = null, lastSuccessAt = nowMs)
            } else if (countFailures) {
                val first = if (h.consecutiveFailures == 0) nowMs else h.firstFailureAt
                h = h.copy(consecutiveFailures = h.consecutiveFailures + 1, firstFailureAt = first, lastFailureAt = nowMs)
            }
            relayHealth[key] = h
        }
        pruneHealth()
        saveHealth()
    }

    private suspend fun fetchAll(client: RelayTransport, relays: List<String>, filter: String): List<Triple<String, List<String>?, String?>> =
        coroutineScope {
            relays.map { relay ->
                async(Dispatchers.IO) {
                    try {
                        Triple(relay, client.fetch(filter, relay), null)
                    } catch (e: Exception) {
                        Triple(relay, null, e.message ?: e.javaClass.simpleName)
                    }
                }
            }.awaitAll()
        }

    private fun wrapFilter(limit: Int = 5000): String =
        "{\"kinds\":[1059],\"#p\":[\"$identityPubHex\"],\"limit\":$limit}"

    /**
     * Queries healthy peers for NIP-66 kind-30166 events, live-probes the failed relay and the
     * candidate, and replaces at most one relay per sync when all safety checks pass.
     */
    private suspend fun discoverReplacementIfNeeded(
        client: RelayTransport,
        statuses: List<RelayStatus>,
        nowMs: Long,
    ): List<RelayReplacement> {
        val replacements = ArrayList<RelayReplacement>()
        if (discoveryConfig.maxReplacementsPerSync <= 0) return replacements
        val statusByKey = HashMap<String, RelayStatus>()
        for (status in statuses) statusByKey[RelayDirectory.normalizeRelayURL(status.relay)] = status
        val eligible = ArrayList<RelayEntry>()
        for (entry in relayEntries) {
            val key = RelayDirectory.normalizeRelayURL(entry.url)
            val status = statusByKey[key]
            if (status == null || status.reachable) continue
            val h = relayHealth[key] ?: continue
            val first = h.firstFailureAt ?: continue
            if (h.consecutiveFailures >= discoveryConfig.failureThreshold && nowMs - first >= discoveryConfig.minFailureSpanMs) {
                eligible.add(entry)
            }
        }
        if (eligible.isEmpty()) return replacements
        if (discoveryConfig.discoveryCooldownMs > 0) {
            val last = settingLong(relayDiscoveryLastAtKey)
            if (last > 0 && nowMs - last < discoveryConfig.discoveryCooldownMs) return replacements
        }
        val healthySources = statuses.filter { it.reachable }.map { it.relay }
        val probeFilter = wrapFilter(limit = 1)
        for (oldEntry in eligible) {
            if (replacements.size >= discoveryConfig.maxReplacementsPerSync) break
            val oldKey = RelayDirectory.normalizeRelayURL(oldEntry.url)
            // Re-probe the old relay first: if it answers now, the failure was transient and it stays.
            val oldProbeOk = try {
                client.fetch(probeFilter, oldEntry.url)
                true
            } catch (e: Exception) {
                false
            }
            if (oldProbeOk) {
                val h = relayHealth[oldKey] ?: RelayHealth(url = oldKey)
                relayHealth[oldKey] = h.copy(consecutiveFailures = 0, firstFailureAt = null, lastSuccessAt = nowMs)
                saveHealth()
                continue
            }
            store.setSetting(relayDiscoveryLastAtKey, nowMs.toString())
            if (healthySources.isEmpty()) continue
            val monitorFilter = "{\"kinds\":[30166],\"#N\":[\"59\"],\"limit\":500}"
            val monitorResults = fetchAll(client, healthySources, monitorFilter)
            val rawEvents = ArrayList<String>()
            for ((_, events, _) in monitorResults) {
                if (events != null) rawEvents.addAll(events)
            }
            val events = rawEvents.mapNotNull { NostrEvent.parse(it) }
            val existingKeys = relayEntries.map { RelayDirectory.normalizeRelayURL(it.url) }.toSet()
            val candidates = Nip66RelayDiscovery.selectCandidates(
                events = events,
                existingRelayKeys = existingKeys,
                nowSeconds = nowMs / 1000,
                config = discoveryConfig,
            )
            if (candidates.isEmpty()) continue
            for (candidate in candidates) {
                val candidateOk = try {
                    client.fetch(probeFilter, candidate.url)
                    true
                } catch (e: Exception) {
                    false
                }
                if (!candidateOk) continue
                val newEntry = RelayEntry(candidate.url, oldEntry.read, oldEntry.write)
                val idx = relayEntries.indexOfFirst { RelayDirectory.normalizeRelayURL(it.url) == oldKey }
                if (idx < 0) break
                val updated = relayEntries.toMutableList()
                updated[idx] = newEntry
                val cleaned = try { RelayDirectory.normalizeEntries(updated) } catch (e: Exception) { break }
                relayEntries = cleaned
                persistEntries(cleaned)
                relayHealth.remove(oldKey)
                val newKey = RelayDirectory.normalizeRelayURL(newEntry.url)
                relayHealth[newKey] = RelayHealth(url = newKey, lastSuccessAt = nowMs)
                pruneHealth()
                saveHealth()
                markRelayListDirty()
                store.setSetting(relayDiscoveryLastAtKey, nowMs.toString())
                replacements.add(RelayReplacement(oldEntry.url, newEntry.url))
                break
            }
        }
        return replacements
    }

    // MARK: Blossom media servers (BUD-03 kind 10063)

    /** Locally configured ordered Blossom servers (settings key media_servers). */
    fun readMediaServers(): List<String> {
        val raw = store.getSetting(mediaServersKey) ?: return emptyList()
        return try {
            Blossom.normalizeServerList(parseStringArray(raw), Blossom.UrlOptions(allowLoopbackBlossom))
        } catch (e: Exception) {
            emptyList()
        }
    }

    /** Validates and persists the ordered Blossom server list, marking it dirty for the next Sync. */
    fun setMediaServers(servers: List<String>): List<String> {
        val cleaned = ArrayList<String>()
        for (raw in servers) {
            val trimmed = raw.trim()
            if (trimmed.isEmpty()) continue
            val normalized = Blossom.normalizeServerURL(trimmed, Blossom.UrlOptions(allowLoopbackBlossom))
                ?: throw IllegalArgumentException("Invalid Blossom server URL: $trimmed. Use a secure HTTPS server address (plain HTTP is only accepted for loopback local testing).")
            if (!cleaned.contains(normalized)) cleaned.add(normalized)
            if (cleaned.size > Blossom.MAX_SERVERS) throw IllegalArgumentException("At most 16 Blossom media servers are supported.")
        }
        val nowMs = now()
        store.setSetting(mediaServersKey, Json.stringArray(cleaned))
        store.setSetting(mediaListUpdatedAtKey, nowMs.toString())
        store.setSetting(mediaListPendingEventKey, "")
        if (cleaned.isEmpty()) {
            // Clearing the local list does not publish an empty kind-10063 event; mark the remote
            // list as seen so a stale remote list is not immediately re-imported.
            store.setSetting(mediaListDirtyKey, "0")
            val existingSeen = settingLong(mediaListLastSeenAtKey)
            store.setSetting(mediaListLastSeenAtKey, maxOf(existingSeen, nowMs / 1000).toString())
        } else {
            store.setSetting(mediaListDirtyKey, "1")
        }
        return cleaned
    }

    /**
     * Fetches and reconciles the identity's kind-10063 Blossom server list (mirrors web
     * syncFile/syncMediaListMetadata) and publishes local changes to the write relays.
     */
    private suspend fun syncMediaListMetadata(client: RelayTransport, nowMs: Long) {
        val entries = relayEntries
        var currentList = readMediaServers()
        val filter = "{\"kinds\":[${Blossom.KIND_SERVER_LIST}],\"authors\":[\"$identityPubHex\"],\"limit\":5}"
        val fetchResults = fetchAll(client, entries.map { it.url }, filter)
        var best: NostrEvent? = null
        val seenIds = HashSet<String>()
        for ((_, events, _) in fetchResults) {
            if (events == null) continue
            for (raw in events) {
                val ev = NostrEvent.parse(raw) ?: continue
                if (ev.kind != Blossom.KIND_SERVER_LIST || ev.pubkey != identityPubHex || !ev.verify()) continue
                val id = ev.id ?: continue
                if (!seenIds.add(id)) continue
                val current = best
                if (current == null) {
                    best = ev
                } else {
                    val currentId = current.id ?: ""
                    if (ev.createdAt > current.createdAt || (ev.createdAt == current.createdAt && id < currentId)) best = ev
                }
            }
        }
        var dirty = mediaListDirty
        var lastSeenAt = settingLong(mediaListLastSeenAtKey)
        var lastSeenId = settingString(mediaListLastSeenIdKey) ?: ""
        val updatedAtMs = settingLong(mediaListUpdatedAtKey)
        val remote = best
        if (remote != null) {
            val remoteId = remote.id
            if (remoteId != null) {
                val beats = remote.createdAt > lastSeenAt ||
                    (remote.createdAt == lastSeenAt && (lastSeenId.isEmpty() || remoteId < lastSeenId))
                if (beats) {
                    val remoteList = Blossom.parseServerListEvent(remote, Blossom.UrlOptions(allowLoopbackBlossom)) ?: emptyList()
                    val localWins = dirty && updatedAtMs / 1000 >= remote.createdAt
                    if (localWins) {
                        lastSeenAt = remote.createdAt
                        lastSeenId = remoteId
                        val pendingRaw = settingString(mediaListPendingEventKey) ?: ""
                        if (pendingRaw.isNotEmpty()) {
                            val pending = NostrEvent.parse(pendingRaw)
                            if (pending != null && pending.createdAt <= remote.createdAt) {
                                store.setSetting(mediaListPendingEventKey, "")
                            }
                        }
                    } else if (currentList.isNotEmpty() && remoteList.size < currentList.size) {
                        // Thin list never overwrites a fuller one: keep the union in remote priority
                        // order and mark the merged list for publication on this Sync.
                        val merged = ArrayList<String>(remoteList)
                        for (server in currentList) {
                            if (!merged.contains(server)) merged.add(server)
                        }
                        currentList = Blossom.normalizeServerList(merged, Blossom.UrlOptions(allowLoopbackBlossom))
                        store.setSetting(mediaServersKey, Json.stringArray(currentList))
                        store.setSetting(mediaListDirtyKey, "1")
                        store.setSetting(mediaListUpdatedAtKey, nowMs.toString())
                        store.setSetting(mediaListPendingEventKey, "")
                        dirty = true
                        lastSeenAt = remote.createdAt
                        lastSeenId = remoteId
                    } else {
                        currentList = remoteList
                        store.setSetting(mediaServersKey, Json.stringArray(currentList))
                        store.setSetting(mediaListDirtyKey, "0")
                        store.setSetting(mediaListPendingEventKey, "")
                        store.setSetting(mediaListUpdatedAtKey, (remote.createdAt * 1000).toString())
                        dirty = false
                        lastSeenAt = remote.createdAt
                        lastSeenId = remoteId
                    }
                }
            }
        }
        store.setSetting(mediaListLastSeenAtKey, lastSeenAt.toString())
        store.setSetting(mediaListLastSeenIdKey, lastSeenId)
        if (!dirty) return
        if (currentList.isEmpty()) {
            store.setSetting(mediaListDirtyKey, "0")
            store.setSetting(mediaListPendingEventKey, "")
            return
        }
        val lastPublishedAt = settingLong(mediaListLastPublishedAtKey)
        val nowSec = nowMs / 1000
        var pendingEvent: NostrEvent? = null
        val pendingRaw = settingString(mediaListPendingEventKey) ?: ""
        if (pendingRaw.isNotEmpty()) {
            val ev = NostrEvent.parse(pendingRaw)
            val pendingList = ev?.let { Blossom.parseServerListEvent(it, Blossom.UrlOptions(allowLoopbackBlossom)) }
            if (ev != null && ev.kind == Blossom.KIND_SERVER_LIST && ev.pubkey == identityPubHex && ev.verify() &&
                ev.createdAt > lastSeenAt && ev.createdAt > lastPublishedAt &&
                pendingList != null && pendingList == currentList
            ) {
                pendingEvent = ev
            }
        }
        if (pendingEvent == null) {
            val createdAt = maxOf(nowSec, maxOf(lastSeenAt, lastPublishedAt) + 1)
            val ev = try {
                Blossom.makeSignedServerListEvent(
                    currentList,
                    identityPriv,
                    identityPubHex,
                    createdAt,
                    Blossom.UrlOptions(allowLoopbackBlossom),
                )
            } catch (e: Exception) {
                return
            }
            pendingEvent = ev
            store.setSetting(mediaListPendingEventKey, ev.signedJson())
        }
        val event = pendingEvent
        val eventId = event.id ?: return
        val writeRelays = relayEntries.filter { it.write }.map { it.url }
        if (writeRelays.isEmpty()) return
        val eventJson = event.signedJson()
        val publishResults = coroutineScope {
            writeRelays.map { relay ->
                async(Dispatchers.IO) {
                    try {
                        client.publish(eventJson, relay)
                        true
                    } catch (e: Exception) {
                        false
                    }
                }
            }.awaitAll()
        }
        if (publishResults.any { it }) {
            store.setSetting(mediaListDirtyKey, "0")
            store.setSetting(mediaListPendingEventKey, "")
            store.setSetting(mediaListLastPublishedAtKey, event.createdAt.toString())
            store.setSetting(mediaListLastSeenAtKey, maxOf(lastSeenAt, event.createdAt).toString())
            store.setSetting(mediaListLastSeenIdKey, eventId)
            store.setSetting(mediaListLastSyncedAtKey, nowMs.toString())
        }
    }

    /**
     * Fetches and reconciles the identity's NIP-65 kind-10002 relay list and publishes local
     * changes (manual edits, QR hints, discovery replacements) to the write relays.
     */
    private suspend fun syncRelayListMetadata(client: RelayTransport, nowMs: Long) {
        val entries = relayEntries
        val filter = "{\"kinds\":[10002],\"authors\":[\"$identityPubHex\"],\"limit\":5}"
        val fetchResults = fetchAll(client, entries.map { it.url }, filter)
        val rawEvents = ArrayList<String>()
        for ((_, events, _) in fetchResults) {
            if (events != null) rawEvents.addAll(events)
        }
        var best: NostrEvent? = null
        val seenIds = HashSet<String>()
        for (raw in rawEvents) {
            val ev = NostrEvent.parse(raw) ?: continue
            if (ev.kind != Nip65RelayList.kind || ev.pubkey != identityPubHex || !ev.verify()) continue
            val id = ev.id ?: continue
            if (!seenIds.add(id)) continue
            val current = best
            if (current != null) {
                val currentId = current.id ?: ""
                if (ev.createdAt > current.createdAt || (ev.createdAt == current.createdAt && id < currentId)) best = ev
            } else {
                best = ev
            }
        }
        var dirty = relayListDirty
        var lastSeenAt = settingLong(relayListLastSeenAtKey)
        var lastSeenId = settingString(relayListLastSeenIdKey) ?: ""
        val updatedAtMs = settingLong(relayListUpdatedAtKey)
        val remote = best
        val remoteId = remote?.id
        if (remote != null && remoteId != null) {
            val beats = remote.createdAt > lastSeenAt || (remote.createdAt == lastSeenAt && (lastSeenId.isEmpty() || remoteId < lastSeenId))
            val remoteEntries = if (beats) Nip65RelayList.parseEntries(remote) else null
            if (remoteEntries != null) {
                val localWins = dirty && updatedAtMs / 1000 >= remote.createdAt
                if (localWins) {
                    lastSeenAt = remote.createdAt
                    lastSeenId = remoteId
                    val pendingRaw = settingString(relayListPendingEventKey) ?: ""
                    val pending = if (pendingRaw.isNotEmpty()) NostrEvent.parse(pendingRaw) else null
                    if (pending != null && pending.createdAt <= remote.createdAt) {
                        store.setSetting(relayListPendingEventKey, "")
                    }
                } else if (relayEntries.isNotEmpty() && remoteEntries.size < relayEntries.size) {
                    // Thin list never overwrites a fuller one: keep the union in remote priority
                    // order and mark the merged list for publication on this Sync.
                    val merged = ArrayList(remoteEntries)
                    val seenKeys = HashSet<String>()
                    for (entry in merged) seenKeys.add(RelayDirectory.normalizeRelayURL(entry.url))
                    for (entry in relayEntries) {
                        val key = RelayDirectory.normalizeRelayURL(entry.url)
                        if (seenKeys.add(key)) merged.add(entry)
                    }
                    relayEntries = merged
                    persistEntries(merged)
                    pruneHealth()
                    saveHealth()
                    store.setSetting(relayListDirtyKey, "1")
                    store.setSetting(relayListUpdatedAtKey, nowMs.toString())
                    store.setSetting(relayListPendingEventKey, "")
                    dirty = true
                    lastSeenAt = remote.createdAt
                    lastSeenId = remoteId
                } else {
                    relayEntries = remoteEntries
                    persistEntries(remoteEntries)
                    pruneHealth()
                    saveHealth()
                    dirty = false
                    lastSeenAt = remote.createdAt
                    lastSeenId = remoteId
                    store.setSetting(relayListDirtyKey, "0")
                    store.setSetting(relayListPendingEventKey, "")
                    store.setSetting(relayListUpdatedAtKey, (remote.createdAt * 1000).toString())
                }
            }
        }
        store.setSetting(relayListLastSeenAtKey, lastSeenAt.toString())
        store.setSetting(relayListLastSeenIdKey, lastSeenId)
        if (!dirty) return
        val lastPublishedAt = settingLong(relayListLastPublishedAtKey)
        val nowSec = nowMs / 1000
        var pendingEvent: NostrEvent? = null
        val pendingRaw = settingString(relayListPendingEventKey) ?: ""
        if (pendingRaw.isNotEmpty()) {
            val ev = NostrEvent.parse(pendingRaw)
            if (ev != null && ev.kind == Nip65RelayList.kind && ev.pubkey == identityPubHex && ev.verify() &&
                ev.createdAt > lastSeenAt && ev.createdAt > lastPublishedAt &&
                ev.tags == Nip65RelayList.tags(relayEntries)) {
                pendingEvent = ev
            }
        }
        if (pendingEvent == null) {
            val createdAt = maxOf(nowSec, maxOf(lastSeenAt, lastPublishedAt) + 1)
            val ev = try {
                Nip65RelayList.makeSignedEvent(relayEntries, identityPriv, identityPubHex, createdAt)
            } catch (e: Exception) {
                return
            }
            pendingEvent = ev
            store.setSetting(relayListPendingEventKey, ev.signedJson())
        }
        val event = pendingEvent
        val eventId = event.id ?: return
        val writeRelays = relayEntries.filter { it.write }.map { it.url }
        if (writeRelays.isEmpty()) return
        val eventJson = event.signedJson()
        var acked = false
        val publishResults = coroutineScope {
            writeRelays.map { relay ->
                async(Dispatchers.IO) {
                    try {
                        client.publish(eventJson, relay)
                        true
                    } catch (e: Exception) {
                        false
                    }
                }
            }.awaitAll()
        }
        if (publishResults.any { it }) acked = true
        if (acked) {
            store.setSetting(relayListDirtyKey, "0")
            store.setSetting(relayListPendingEventKey, "")
            store.setSetting(relayListLastPublishedAtKey, event.createdAt.toString())
            store.setSetting(relayListLastSeenAtKey, maxOf(lastSeenAt, event.createdAt).toString())
            store.setSetting(relayListLastSeenIdKey, eventId)
        }
    }

    suspend fun sync(client: RelayTransport = RelayClient()): SyncSummary = withContext(Dispatchers.IO) {
        val started = now()
        val entriesSnapshot = relayEntries
        val relays = entriesSnapshot.map { it.url }
        val statusMap = LinkedHashMap<String, RelayStatus>()
        val statusIndex = HashMap<String, Int>()
        relays.forEachIndexed { i, r ->
            statusMap[r] = RelayStatus(r)
            statusIndex[r] = i
        }
        var published = 0
        var duplicates = 0
        var applied = 0
        var appliedMeta = 0
        var appliedClientStates = 0
        var invalid = 0
        val resurrectedTitles = ArrayList<String>()

        // Phase 1: publish pending wraps to the write/outbox relays.
        val writeRelays = entriesSnapshot.filter { it.write }.map { it.url }
        val pending = store.pendingOutbox()
        // Never publish mc2 sidecars while the computed gate is blocked (or sharing is off).
        val sidecarGateAllowed by lazy { metaSharingEnabled && evaluateGate("mc2").allowed }
        for (entry in pending) {
            if (store.sidecarOpExists(entry.noteId, entry.opId) && !sidecarGateAllowed) continue
            var acked = false
            for (relay in writeRelays) {
                val cur = statusMap[relay] ?: continue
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

        // Phase 2: fetch wraps addressed to this identity from all configured inbox/outbox relays.
        val filter = wrapFilter()
        val results = fetchAll(client, relays, filter)
        val allEvents = ArrayList<String>()
        for ((relay, events, err) in results) {
            val cur = statusMap[relay] ?: continue
            if (events != null) {
                statusMap[relay] = cur.copy(fetchOk = true, fetchedEvents = events.size)
                allEvents.addAll(events)
            } else {
                statusMap[relay] = cur.copy(fetchError = err ?: "fetch failed")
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
                is IngestOutcome.AppliedMeta -> appliedMeta += 1
                is IngestOutcome.AppliedClientState -> appliedClientStates += 1
                is IngestOutcome.Duplicate -> duplicates += 1
                is IngestOutcome.Unsupported -> {}
                is IngestOutcome.Invalid -> invalid += 1
            }
        }

        // Successful sync: at least one relay completed the fetch phase. Publish our own mc3
        // record (per cadence) only after that success; never after a failed sync.
        val fetchSucceeded = statusMap.values.any { it.fetchOk }
        if (fetchSucceeded) {
            published += maybePublishOwnClientState(client, writeRelays, statusMap)
        }

        // Update per-relay health with hysteresis, then discover replacements only for confirmed-unusable relays.
        val healthNow = now()
        val statuses = relays.map { statusMap[it]!! }
        updateRelayHealth(statuses, healthNow)
        val replaced = discoverReplacementIfNeeded(client, statuses, healthNow)
        // Reconcile/advertise the shared NIP-65 relay list (includes any discovery replacement).
        syncRelayListMetadata(client, now())
        // Reconcile/advertise the shared Blossom media server list (BUD-03 kind 10063).
        syncMediaListMetadata(client, now())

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
            relays = statuses,
            replacedRelays = if (replaced.isEmpty()) null else replaced,
            appliedMeta = appliedMeta,
            appliedClientStates = appliedClientStates,
        )
        saveLastSync(summary)
        summary
    }

    private fun frontierAdvanced(prev: ClientFrontier, next: ClientFrontier): Boolean {
        for ((author, entry) in next.ops) {
            val p = prev.ops[author] ?: return true
            if (entry.count > p.count) return true
            if (OperationKey.compare(entry.latestKey, p.latestKey) > 0) return true
        }
        return false
    }

    private fun cadenceShouldPublish(nowMs: Long, frontier: ClientFrontier, build: ClientBuildInfo, capabilities: List<String>): Boolean {
        val last = store.clientStateFor(deviceId) ?: return true
        if (last.build != build) return true
        if (last.capabilities != capabilities) return true
        if (frontierAdvanced(last.frontier, frontier)) return true
        if (nowMs - last.updatedAt > ClientState.HEARTBEAT_INTERVAL_MS) return true
        return false
    }

    /**
     * Publishes this device's mc3 record after a successful sync when the cadence rule fires
     * (first publish, build/capability change, frontier advanced, or >24h heartbeat).
     * Returns the number of wraps published in this sync.
     */
    private suspend fun maybePublishOwnClientState(
        client: RelayTransport,
        writeRelays: List<String>,
        statusMap: LinkedHashMap<String, RelayStatus>,
    ): Int {
        val nowMs = now()
        val frontier = localFrontier()
        val build = BuildInfo.current
        val caps = currentCapabilities()
        if (!cadenceShouldPublish(nowMs, frontier, build, caps)) return 0
        val last = store.clientStateFor(deviceId)
        val seq = maxOf(settingLong(clientStateSeqKey(deviceId)) + 1, (last?.seq ?: 0L) + 1)
        val state = ClientState(
            device = deviceId,
            platform = BuildInfo.PLATFORM,
            build = build,
            capabilities = caps,
            seq = seq,
            updatedAt = nowMs,
            lastSyncedAt = nowMs,
            frontier = frontier,
        )
        val (rumor, _) = GiftWrap.makeClientStateRumor(state, identityPubHex)
        val rumorId = rumor.id ?: return 0
        val wrap = GiftWrap.createClientStateWrap(state, identityPriv, identityPubHex, nowMs)
        val wrapId = wrap.id ?: return 0
        store.storeLocalClientState(state, rumorId, wrap, wrap.signedJson(), nowMs)
        store.setSetting(clientStateSeqKey(deviceId), seq.toString())
        val wrapJson = wrap.signedJson()
        var acked = false
        for (relay in writeRelays) {
            val cur = statusMap[relay] ?: continue
            statusMap[relay] = cur.copy(publishAttempts = cur.publishAttempts + 1)
            try {
                client.publish(wrapJson, relay)
                val c2 = statusMap[relay]!!
                statusMap[relay] = c2.copy(publishSuccesses = c2.publishSuccesses + 1)
                acked = true
            } catch (e: Exception) {
                val c2 = statusMap[relay]!!
                val err = "${wrapId.take(12)}…: ${e.message ?: e.javaClass.simpleName}"
                if (c2.publishErrors.size < 5) statusMap[relay] = c2.copy(publishErrors = c2.publishErrors + err)
            }
        }
        if (acked) {
            store.markPublished(wrapId)
            return 1
        }
        return 0
    }

    companion object {
        /** Settings key holding the last completed sync summary as JSON (persists across relaunches). */
        const val lastSyncSettingKey = "last_sync"
        const val relayEntriesSettingKey = "relay_entries"
        const val relayListDirtyKey = "relay_list_dirty"
        const val relayListUpdatedAtKey = "relay_list_updated_at"
        const val relayListPendingEventKey = "relay_list_pending_event"
        const val relayListLastPublishedAtKey = "relay_list_last_published_at"
        const val relayListLastSeenAtKey = "relay_list_last_seen_at"
        const val relayListLastSeenIdKey = "relay_list_last_seen_id"
        const val mediaServersKey = "media_servers"
        const val mediaListDirtyKey = "media_list_dirty"
        const val mediaListUpdatedAtKey = "media_list_updated_at"
        const val mediaListPendingEventKey = "media_list_pending_event"
        const val mediaListLastPublishedAtKey = "media_list_last_published_at"
        const val mediaListLastSeenAtKey = "media_list_last_seen_at"
        const val mediaListLastSeenIdKey = "media_list_last_seen_id"
        const val mediaListLastSyncedAtKey = "media_list_last_synced_at"
        const val relayHealthKey = "relay_health"
        const val relayDiscoveryLastAtKey = "relay_discovery_last_at"

        /** Explicit opt-in gate for publishing mc2 sidecars (default off). */
        const val metaSharingSettingKey = "share_meta"

        /** One-time mc2 upgrade repair marker (clears processed_events once). */
        const val rescanSettingKey = "mc2_rescan_v1"

        /** One-time mc3 client-state repair marker (clears processed_events once). */
        const val clientStateRescanSettingKey = "client_state_rescan_v1"

        /** Local exclusion list of forgotten device ids (JSON array, settings key). */
        const val forgottenDevicesKey = "forgotten_devices"

        /** Legacy single host Device Roster Record sequence key (migrated to per-device keys). */
        const val legacyClientStateSeqKey = "client_state_seq"

        /** Per-device persisted sequence key: `client_state_seq:<device-id>`. */
        fun clientStateSeqKey(deviceId: String): String = "client_state_seq:$deviceId"

        /** A relay URL must be a ws:// or wss:// URL with a non-empty host and no whitespace. */
        fun isValidRelayUrl(raw: String): Boolean = RelayDirectory.isValidRelayURL(raw)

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
