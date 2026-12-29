package city.markdown.core

import java.net.URI
import java.util.Locale

/** A configured relay with NIP-65 inbox (read) and outbox (write) roles. */
data class RelayEntry(val url: String, val read: Boolean = true, val write: Boolean = true) {
    /**
     * Canonical one-line spec used by settings and the persisted relay_entries setting:
     * plain URL for both roles, otherwise "URL read" / "URL write".
     */
    val spec: String
        get() = when {
            read && write -> url
            read -> "$url read"
            write -> "$url write"
            else -> url
        }

    val rolesLabel: String
        get() = when {
            read && write -> "inbox+outbox"
            read -> "inbox"
            write -> "outbox"
            else -> "none"
        }
}

/** Recorded when dynamic discovery replaces an unusable relay with a verified candidate. */
data class RelayReplacement(val old: String, val new: String)

/** Persisted per-relay sync health used for hysteresis before replacing a relay. */
data class RelayHealth(
    val url: String,
    val consecutiveFailures: Int = 0,
    val firstFailureAt: Long? = null,
    val lastFailureAt: Long? = null,
    val lastSuccessAt: Long? = null,
) {
    val isHealthy: Boolean get() = consecutiveFailures == 0
}

/** Conservative thresholds for NIP-66 relay discovery/replacement. Tests inject shorter values. */
data class RelayDiscoveryConfig(
    val failureThreshold: Int = 3,
    val minFailureSpanMs: Long = 60 * 60 * 1000L,
    val discoveryCooldownMs: Long = 60 * 60 * 1000L,
    val maxMonitorAgeSeconds: Long = 7L * 24 * 60 * 60,
    val minMonitorAgreement: Int = 2,
    val maxReplacementsPerSync: Int = 1,
)

/** Relay URL validation, normalization and role-spec parsing shared by the app and tests. */
object RelayDirectory {
    /** A relay URL must be a ws:// or wss:// URL with a non-empty host and no whitespace. */
    fun isValidRelayURL(raw: String): Boolean {
        val s = raw.trim()
        if (s.isEmpty() || s.any { it.isWhitespace() }) return false
        return try {
            val uri = URI(s)
            val scheme = uri.scheme?.lowercase(Locale.ROOT)
            (scheme == "ws" || scheme == "wss") && !uri.host.isNullOrEmpty() && uri.userInfo == null
        } catch (e: Exception) {
            false
        }
    }

    /** Canonical comparison form: lowercase scheme/host, drop default port and trailing slashes, no fragment. */
    fun normalizeRelayURL(raw: String): String {
        val s = raw.trim()
        val uri = try { URI(s) } catch (e: Exception) { return s.lowercase(Locale.ROOT) }
        val scheme = uri.scheme?.lowercase(Locale.ROOT) ?: return s.lowercase(Locale.ROOT)
        val host = uri.host?.lowercase(Locale.ROOT) ?: return s.lowercase(Locale.ROOT)
        val port = if ((scheme == "wss" && uri.port == 443) || (scheme == "ws" && uri.port == 80)) -1 else uri.port
        var path = uri.rawPath ?: ""
        while (path.endsWith("/")) path = path.dropLast(1)
        val hostPart = if (host.contains(":")) "[$host]" else host
        return buildString {
            append(scheme).append("://").append(hostPart)
            if (port != -1) append(':').append(port)
            append(path)
        }
    }

    /**
     * Parses a relay editor/persistence line such as wss://relay.example, wss://relay.example read
     * or wss://relay.example write. Throws IllegalArgumentException on bad URLs or role tokens.
     */
    fun parseEntrySpec(raw: String): RelayEntry {
        val trimmed = raw.trim()
        val tokens = trimmed.split(Regex("\\s+")).filter { it.isNotEmpty() }
        val urlToken = tokens.firstOrNull() ?: throw IllegalArgumentException("empty relay entry")
        if (!isValidRelayURL(urlToken)) {
            throw IllegalArgumentException("invalid relay URL: $urlToken. Expected ws:// or wss:// URLs with a host.")
        }
        var read = false
        var write = false
        val roles = tokens.drop(1)
        if (roles.isEmpty()) {
            read = true
            write = true
        } else {
            for (roleRaw in roles) {
                when (roleRaw.lowercase(Locale.ROOT)) {
                    "read", "inbox" -> read = true
                    "write", "outbox" -> write = true
                    "both", "rw" -> { read = true; write = true }
                    else -> throw IllegalArgumentException("invalid relay role: $roleRaw. Expected read, write or both.")
                }
            }
        }
        return RelayEntry(urlToken, read, write)
    }

    /** Splits editor text on newlines/commas and parses entries, deduping by normalized URL and merging roles. */
    fun parseRelayLines(text: String): List<RelayEntry> {
        val chunks = text.split('\n', ',')
        val entries = ArrayList<RelayEntry>()
        val index = HashMap<String, Int>()
        var sawAny = false
        for (chunk in chunks) {
            val trimmed = chunk.trim()
            if (trimmed.isEmpty()) continue
            sawAny = true
            val entry = parseEntrySpec(trimmed)
            val key = normalizeRelayURL(entry.url)
            val i = index[key]
            if (i != null) {
                entries[i] = entries[i].copy(read = entries[i].read || entry.read, write = entries[i].write || entry.write)
            } else {
                index[key] = entries.size
                entries.add(entry)
            }
        }
        if (!sawAny) throw IllegalArgumentException("at least one relay URL is required")
        if (entries.none { it.write }) throw IllegalArgumentException("at least one write (outbox) relay is required")
        return entries
    }

    /** Validates and dedupes a list of entries (used for settings/remote NIP-65 lists). */
    fun normalizeEntries(rawEntries: List<RelayEntry>): List<RelayEntry> {
        val cleaned = ArrayList<RelayEntry>()
        val index = HashMap<String, Int>()
        val invalid = ArrayList<String>()
        for (raw in rawEntries) {
            val url = raw.url.trim()
            if (url.isEmpty()) continue
            if (!isValidRelayURL(url)) {
                invalid.add(url)
                continue
            }
            if (!raw.read && !raw.write) continue
            val key = normalizeRelayURL(url)
            val i = index[key]
            if (i != null) {
                cleaned[i] = cleaned[i].copy(read = cleaned[i].read || raw.read, write = cleaned[i].write || raw.write)
            } else {
                index[key] = cleaned.size
                cleaned.add(RelayEntry(url, raw.read, raw.write))
            }
        }
        if (invalid.isNotEmpty()) {
            throw IllegalArgumentException("invalid relay URL${if (invalid.size > 1) "s" else ""}: ${invalid.joinToString(", ")}. Expected ws:// or wss:// URLs with a host.")
        }
        if (cleaned.isEmpty()) throw IllegalArgumentException("at least one relay URL is required")
        if (cleaned.none { it.write }) throw IllegalArgumentException("at least one write (outbox) relay is required")
        return cleaned
    }

    fun entries(fromURLs: List<String>): List<RelayEntry> = fromURLs.map { RelayEntry(it, read = true, write = true) }
}

/** NIP-65 relay list metadata (kind 10002). */
object Nip65RelayList {
    const val kind = 10002

    fun tags(entries: List<RelayEntry>): List<List<String>> {
        val tags = ArrayList<List<String>>()
        for (entry in entries) {
            when {
                entry.read && entry.write -> tags.add(listOf("r", entry.url))
                entry.read -> tags.add(listOf("r", entry.url, "read"))
                entry.write -> tags.add(listOf("r", entry.url, "write"))
            }
        }
        return tags
    }

    /** Builds and signs a kind-10002 replaceable event with the identity key. */
    fun makeSignedEvent(entries: List<RelayEntry>, identityPriv: ByteArray, identityPubHex: String, createdAt: Long): NostrEvent {
        var event = NostrEvent(kind = kind, pubkey = identityPubHex, createdAt = createdAt, tags = tags(entries), content = "")
        val id = event.computeId()
        val idBytes = Hex.decode(id) ?: throw IllegalArgumentException("failed to sign relay list event")
        val sig = Crypto.schnorrSign(idBytes, identityPriv)
        event = event.copy(id = id, sig = Hex.encode(sig))
        return event
    }

    /** Validates a kind-10002 event and extracts its relay entries. Returns null for invalid/empty lists. */
    fun parseEntries(event: NostrEvent): List<RelayEntry>? {
        if (event.kind != kind || !event.verify()) return null
        val entries = ArrayList<RelayEntry>()
        val index = HashMap<String, Int>()
        for (tag in event.tags) {
            if (tag.size < 2 || tag[0] != "r") continue
            val rawURL = tag[1].trim()
            if (!RelayDirectory.isValidRelayURL(rawURL)) continue
            val marker = if (tag.size >= 3) tag[2].lowercase(Locale.ROOT) else ""
            val read: Boolean
            val write: Boolean
            when (marker) {
                "" -> { read = true; write = true }
                "read" -> { read = true; write = false }
                "write" -> { read = false; write = true }
                else -> continue
            }
            val key = RelayDirectory.normalizeRelayURL(rawURL)
            val i = index[key]
            if (i != null) {
                entries[i] = entries[i].copy(read = entries[i].read || read, write = entries[i].write || write)
            } else {
                index[key] = entries.size
                entries.add(RelayEntry(rawURL, read, write))
            }
        }
        if (entries.isEmpty() || entries.none { it.write }) return null
        return entries
    }
}

/** NIP-66 relay discovery event (kind 30166) candidate selection. */
data class RelayDiscoveryCandidate(
    val url: String,
    val monitorCount: Int,
    val latestCreatedAt: Long,
    val rttOpenMs: Long?,
)

object Nip66RelayDiscovery {
    const val kind = 30166

    private data class MonitorObservation(val createdAt: Long, val rttOpenMs: Long?)

    private fun tagValues(event: NostrEvent, name: String): List<String> =
        event.tags.mapNotNull { tag -> if (tag.size >= 2 && tag[0] == name) tag[1] else null }

    /** True for a public clearnet wss:// relay URL (used to reject local/onion/I2P candidates). */
    fun isPublicClearnetRelayURL(raw: String): Boolean {
        if (!RelayDirectory.isValidRelayURL(raw)) return false
        val uri = try { URI(raw.trim()) } catch (e: Exception) { return false }
        if (uri.scheme?.lowercase(Locale.ROOT) != "wss") return false
        val host = uri.host?.lowercase(Locale.ROOT) ?: return false
        if (host.isEmpty() || host.contains(":")) return false
        if (host == "localhost" || host.endsWith(".local") || host.endsWith(".onion") || host.endsWith(".i2p") || host.endsWith(".localhost")) return false
        if (host == "0.0.0.0" || host.startsWith("127.") || host.startsWith("10.") || host.startsWith("192.168.") || host.startsWith("169.254.")) return false
        if (host.startsWith("172.")) {
            val parts = host.split(".")
            if (parts.size == 4) {
                val second = parts[1].toIntOrNull()
                if (second != null && second in 16..31) return false
            }
        }
        return true
    }

    /**
     * Filters monitor events and returns replacement candidates sorted deterministically by
     * monitor agreement, latency, freshness and URL. Requires fresh signed events from at least
     * minMonitorAgreement distinct monitors, NIP-59/NIP-1 support, clearnet, and no reported
     * write/auth/payment/pow restriction.
     */
    fun selectCandidates(
        events: List<NostrEvent>,
        existingRelayKeys: Set<String>,
        nowSeconds: Long,
        config: RelayDiscoveryConfig = RelayDiscoveryConfig(),
    ): List<RelayDiscoveryCandidate> {
        val observations = HashMap<String, HashMap<String, MonitorObservation>>()
        val displayURL = HashMap<String, String>()
        val disqualified = HashSet<String>()

        for (event in events) {
            if (event.kind != kind) continue
            if (!event.verify()) continue
            if (event.createdAt > nowSeconds + 300) continue
            if (nowSeconds - event.createdAt > config.maxMonitorAgeSeconds) continue
            val pubBytes = Hex.decode(event.pubkey) ?: continue
            if (event.pubkey.length != 64 || pubBytes.size != 32) continue
            val dTag = event.tags.firstOrNull { it.size >= 2 && it[0] == "d" }?.get(1) ?: continue
            val rawURL = dTag.trim()
            if (!isPublicClearnetRelayURL(rawURL)) continue
            val url = RelayDirectory.normalizeRelayURL(rawURL)
            val key = url
            if (key in existingRelayKeys) continue
            if (key in disqualified) continue

            val networkTags = tagValues(event, "n").map { it.lowercase(Locale.ROOT) }
            if (networkTags.isNotEmpty() && "clearnet" !in networkTags) {
                disqualified.add(key)
                continue
            }
            val nipTags = tagValues(event, "N").toSet()
            if ("59" !in nipTags || "1" !in nipTags) continue
            val requirementTags = tagValues(event, "R")
            if (requirementTags.any { it.isNotEmpty() && !it.startsWith("!") }) {
                // A monitor reports auth/payment/writes/pow or another restriction: never use it.
                disqualified.add(key)
                continue
            }
            var rtt: Long? = null
            val rawRtt = tagValues(event, "rtt-open").firstOrNull()
            if (rawRtt != null) {
                val parsed = rawRtt.toLongOrNull()
                if (parsed != null && parsed >= 0) rtt = parsed
            }
            val observation = MonitorObservation(event.createdAt, rtt)
            val perMonitor = observations.getOrPut(key) { HashMap() }
            val prior = perMonitor[event.pubkey]
            if (prior != null) {
                val bestRtt = rtt ?: Long.MAX_VALUE
                val priorRtt = prior.rttOpenMs ?: Long.MAX_VALUE
                if (event.createdAt > prior.createdAt || (event.createdAt == prior.createdAt && bestRtt < priorRtt)) {
                    perMonitor[event.pubkey] = observation
                }
            } else {
                perMonitor[event.pubkey] = observation
            }
            if (!displayURL.containsKey(key)) displayURL[key] = url
        }

        val candidates = ArrayList<RelayDiscoveryCandidate>()
        for ((key, perMonitor) in observations) {
            if (key in disqualified) continue
            val fresh = perMonitor.values.filter { nowSeconds - it.createdAt <= config.maxMonitorAgeSeconds }
            if (fresh.size < maxOf(1, config.minMonitorAgreement)) continue
            val latest = fresh.maxOfOrNull { it.createdAt } ?: 0L
            val rttValues = fresh.mapNotNull { it.rttOpenMs }
            candidates.add(
                RelayDiscoveryCandidate(
                    url = displayURL[key] ?: key,
                    monitorCount = fresh.size,
                    latestCreatedAt = latest,
                    rttOpenMs = rttValues.minOrNull(),
                )
            )
        }
        candidates.sortWith { a, b ->
            val ar = a.rttOpenMs ?: Long.MAX_VALUE
            val br = b.rttOpenMs ?: Long.MAX_VALUE
            when {
                a.monitorCount != b.monitorCount -> b.monitorCount.compareTo(a.monitorCount)
                ar != br -> ar.compareTo(br)
                a.latestCreatedAt != b.latestCreatedAt -> b.latestCreatedAt.compareTo(a.latestCreatedAt)
                else -> a.url.compareTo(b.url)
            }
        }
        return candidates
    }
}
