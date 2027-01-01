package city.markdown.core

import kotlinx.coroutines.CancellationException
import kotlinx.coroutines.Dispatchers
import kotlinx.coroutines.async
import kotlinx.coroutines.awaitAll
import kotlinx.coroutines.coroutineScope
import kotlinx.coroutines.launch
import java.io.ByteArrayOutputStream
import java.util.Locale

/** NIP-23 public Markdown documents signed by the app identity key (docs/PUBLIC_DOCUMENTS_SPEC.md).
 *  Bounds mirror the web reader and the Swift implementation exactly. */
object PublicDocument {
    const val KIND = 30023
    const val MAX_CONTENT_BYTES = 48 * 1024
    const val MAX_EVENT_JSON_BYTES = 120_000
    const val MAX_TITLE_BYTES = 256
    const val MAX_SUMMARY_BYTES = 300
    const val MAX_IMAGE_BYTES = 2048
    const val MAX_TAG_COUNT = 10
    const val MAX_TAG_BYTES = 48
    const val MAX_D_BYTES = 128
    const val MAX_TOTAL_TAGS = 100
    const val MAX_REFERENCE_TAGS = 32
    const val MAX_RELAY_HINTS = 4
    const val CLIENT_TAG = "markdown-city"
    const val LANGUAGE_NAMESPACE = "ISO-639-1"
    const val WEB_ORIGIN = "https://markdown.city"

    private val SLUG = Regex("^[a-z0-9][a-z0-9-]{0,63}$")
    private val PUBLISHED_AT = Regex("^\\d{1,12}$")
    private val SHA64 = Regex("^[0-9a-f]{64}$")
    private val LANGUAGE_CODE = Regex("^[a-z]{2}$")
    private val NOSTR_REF = Regex("nostr:([a-z0-9]{10,2000})", RegexOption.IGNORE_CASE)
    private val CONTROL = Regex("[\\u0000-\\u001f\\u007f]")

    // ISO 639-1 two-letter language codes accepted for NIP-32 self-labels in the ISO-639-1 namespace.
    val ISO_639_1_CODES: Set<String> = (
        "aa ab ae af ak am an ar as av ay az ba be bg bh bi bm bn bo br bs ca ce ch co cr cs cu cv cy da de dv dz ee el en eo es et eu fa ff fi fj fo fr fy ga gd gl gn gu gv ha he hi ho hr ht hu hy hz ia id ie ig ii ik io is it iu ja jv ka kg ki kj kk kl km kn ko kr ks ku kv kw ky la lb lg li ln lo lt lu lv mg mh mi mk ml mn mr ms mt my na nb nd ne ng nl nn no nr nv ny oc oj om or os pa pi pl ps pt qu rm rn ro ru rw sa sc sd se sg si sk sl sm sn so sq sr ss st su sv sw ta te tg th ti tk tl tn to tr ts tt tw ty ug uk ur uz ve vi vo wa wo xh yi yo za zh zu"
        ).split(" ").toSet()

    fun isIso6391Language(value: String): Boolean = LANGUAGE_CODE.matches(value) && ISO_639_1_CODES.contains(value)

    fun isValidSlug(value: String): Boolean = SLUG.matches(value)

    fun shareUrl(naddr: String): String = "$WEB_ORIGIN/#/a/$naddr"

    /** Whitespace controls become a single space so words stay separated; other control
     *  characters are dropped (the reader rejects controls in title and t tags). */
    fun sanitizeText(raw: String, maxBytes: Int): String {
        val out = StringBuilder()
        var pendingSpace = false
        var i = 0
        while (i < raw.length) {
            val cp = raw.codePointAt(i)
            i += Character.charCount(cp)
            if (cp == 0x20 || cp == 0x09 || cp == 0x0a || cp == 0x0b || cp == 0x0c || cp == 0x0d) {
                if (out.isNotEmpty()) pendingSpace = true
                continue
            }
            if (cp == 0x7f || cp <= 0x1f) continue
            if (pendingSpace) {
                out.append(' ')
                pendingSpace = false
            }
            out.appendCodePoint(cp)
        }
        val trimmed = out.toString().trim()
        return clampUtf8(trimmed, maxBytes).trim()
    }

    fun clampUtf8(value: String, maxBytes: Int): String {
        val out = StringBuilder()
        var used = 0
        var i = 0
        while (i < value.length) {
            val cp = value.codePointAt(i)
            val n = Character.charCount(cp)
            val piece = value.substring(i, i + n)
            val size = piece.toByteArray(Charsets.UTF_8).size
            if (used + size > maxBytes) break
            out.append(piece)
            used += size
            i += n
        }
        return out.toString()
    }

    fun sanitizeTitle(raw: String): String = sanitizeText(raw, MAX_TITLE_BYTES)

    fun sanitizeSummary(raw: String): String = sanitizeText(raw, MAX_SUMMARY_BYTES)

    fun sanitizeTags(tags: List<String>): List<String> {
        val out = ArrayList<String>()
        for (raw in tags) {
            val cleaned = sanitizeText(raw, MAX_TAG_BYTES)
            if (cleaned.isEmpty()) continue
            if (out.contains(cleaned)) continue
            out.add(cleaned)
            if (out.size >= MAX_TAG_COUNT) break
        }
        return out
    }

    class PublicPublishException(val code: String, override val message: String) : Exception(message)

    data class RelayOutcome(
        val relay: String,
        val ok: Boolean,
        val error: String?,
    )

    data class MediaOutcome(
        val server: String,
        val sha256: String,
        val ok: Boolean,
        val error: String? = null,
        val url: String? = null,
    )

    data class PublishMetadataInput(
        val summary: String = "",
        val image: String = "",
        val language: String = "",
    )

    data class PublishMetadata(
        val summary: String = "",
        val image: String = "",
        val language: String = "",
    )

    /** Progress events emitted while publishing (mirrors web PublicPublishProgress). */
    sealed class PublishProgress {
        data class LookupDone(val relayCount: Int, val found: Boolean) : PublishProgress()
        data class Relay(val status: String, val relay: String, val error: String? = null) : PublishProgress()
        data class Media(val status: String, val server: String, val sha256: String, val url: String? = null, val error: String? = null) : PublishProgress()
    }

    data class PublishResult(
        val ok: Boolean,
        val unchanged: Boolean,
        val eventJson: String,
        val eventId: String,
        val d: String,
        val createdAt: Long,
        val publishedAt: Long,
        val naddr: String,
        val relayHints: List<String>,
        val relays: List<RelayOutcome>,
        val media: List<MediaOutcome> = emptyList(),
        val code: String,
        val message: String,
    ) {
        val shareUrl: String get() = if (naddr.isEmpty()) "" else PublicDocument.shareUrl(naddr)
        val okRelayCount: Int get() = relays.count { it.ok }
        val okMediaCount: Int get() = media.count { it.ok }
        val hasFailedMedia: Boolean get() = media.any { !it.ok }
    }

    fun failure(code: String, message: String, relays: List<RelayOutcome> = emptyList(), media: List<MediaOutcome> = emptyList()): PublishResult =
        PublishResult(
            ok = false,
            unchanged = false,
            eventJson = "",
            eventId = "",
            d = "",
            createdAt = 0,
            publishedAt = 0,
            naddr = "",
            relayHints = emptyList(),
            relays = relays,
            media = media,
            code = code,
            message = message,
        )

    /** Validates and normalizes optional publish metadata (summary, cover image URL, language). */
    fun normalizePublishMetadata(input: PublishMetadataInput?, allowLoopback: Boolean = false): PublishMetadata {
        if (input == null) return PublishMetadata()
        val summary = sanitizeSummary(input.summary)
        var image = ""
        if (input.image.trim().isNotEmpty()) {
            val trimmed = input.image.trim()
            if (trimmed.toByteArray(Charsets.UTF_8).size > MAX_IMAGE_BYTES ||
                !Blossom.isAllowedMediaURL(trimmed, Blossom.UrlOptions(allowLoopback))
            ) {
                throw PublicPublishException("invalid-note", "Cover image must be a secure HTTPS image address.")
            }
            image = trimmed
        }
        var language = ""
        if (input.language.trim().isNotEmpty()) {
            val trimmed = input.language.trim().lowercase(Locale.ROOT)
            if (!isIso6391Language(trimmed)) {
                throw PublicPublishException("invalid-note", "Language must be a lowercase two-letter ISO 639-1 code.")
            }
            language = trimmed
        }
        return PublishMetadata(summary = summary, image = image, language = language)
    }

    private fun utf8Length(value: String): Int = value.toByteArray(Charsets.UTF_8).size

    private fun normalizePublicRelayUrl(raw: String): String? {
        val trimmed = raw.trim()
        if (trimmed.isEmpty()) return null
        val uri = try { java.net.URI(trimmed) } catch (e: Exception) { return null }
        if (uri.userInfo != null) return null
        val scheme = uri.scheme?.lowercase(Locale.ROOT) ?: return null
        return when (scheme) {
            "wss" -> if (Nip66RelayDiscovery.isPublicClearnetRelayURL(trimmed)) trimmed else null
            "ws" -> {
                val host = uri.host?.lowercase(Locale.ROOT) ?: return null
                val h = if (host.startsWith("[") && host.endsWith("]")) host else host
                if (h == "localhost" || h == "127.0.0.1" || h == "[::1]" || h == "::1") trimmed else null
            }
            else -> null
        }
    }

    private fun referenceTagsFromBody(body: String, maxRefs: Int): List<List<String>> {
        if (body.isEmpty() || maxRefs <= 0) return emptyList()
        val out = ArrayList<MutableList<String>>()
        val seen = HashSet<String>()
        for (match in NOSTR_REF.findAll(body)) {
            if (out.size >= maxRefs) break
            val code = match.groupValues[1].lowercase(Locale.ROOT)
            if (!code.startsWith("npub1") && !code.startsWith("nprofile1") && !code.startsWith("note1") &&
                !code.startsWith("nevent1") && !code.startsWith("naddr1")
            ) continue
            val decoded = Nip19.decode(code) ?: continue
            when (decoded) {
                is Nip19.Pointer.Npub -> {
                    val key = "p:" + decoded.pubkeyHex
                    if (!seen.add(key)) continue
                    out.add(mutableListOf("p", decoded.pubkeyHex))
                }
                is Nip19.Pointer.Nprofile -> {
                    val key = "p:" + decoded.pubkeyHex
                    val hint = decoded.relays.map { normalizePublicRelayUrl(it) }.firstOrNull { it != null }
                    if (!seen.add(key)) {
                        val existing = out.firstOrNull { it.size >= 2 && it[0] == "p" && it[1] == decoded.pubkeyHex }
                        if (existing != null && hint != null && existing.size == 2) existing.add(hint)
                        continue
                    }
                    val tag = mutableListOf("p", decoded.pubkeyHex)
                    if (hint != null) tag.add(hint)
                    out.add(tag)
                }
                is Nip19.Pointer.Note -> {
                    val key = "e:" + decoded.idHex
                    if (!seen.add(key)) continue
                    out.add(mutableListOf("e", decoded.idHex))
                }
                is Nip19.Pointer.Nevent -> {
                    val key = "e:" + decoded.idHex
                    val hint = decoded.relays.map { normalizePublicRelayUrl(it) }.firstOrNull { it != null }
                    if (!seen.add(key)) {
                        val existing = out.firstOrNull { it.size >= 2 && it[0] == "e" && it[1] == decoded.idHex }
                        if (existing != null && hint != null && existing.size == 2) existing.add(hint)
                        continue
                    }
                    val tag = mutableListOf("e", decoded.idHex)
                    if (hint != null) tag.add(hint)
                    out.add(tag)
                }
                is Nip19.Pointer.Naddr -> {
                    val a = decoded
                    if (!SHA64.matches(a.pubkeyHex)) continue
                    if (a.kind < 0 || a.kind > 0xffffffffL) continue
                    if (utf8Length(a.identifier) > 256 || CONTROL.containsMatchIn(a.identifier)) continue
                    val coord = "${a.kind}:${a.pubkeyHex}:${a.identifier}"
                    val key = "a:" + coord
                    val hint = a.relays.map { normalizePublicRelayUrl(it) }.firstOrNull { it != null }
                    if (!seen.add(key)) {
                        val existing = out.firstOrNull { it.size >= 2 && it[0] == "a" && it[1] == coord }
                        if (existing != null && hint != null && existing.size == 2) existing.add(hint)
                        continue
                    }
                    val tag = mutableListOf("a", coord)
                    if (hint != null) tag.add(hint)
                    out.add(tag)
                }
            }
        }
        return out
    }

    /** Builds and signs the kind-30023 event for a saved note with the app identity key.
     *  The document address (d) is the note id, so edits keep the same address and share link. */
    fun buildEvent(
        note: Note,
        identityPriv: ByteArray,
        createdAt: Long,
        publishedAt: Long,
        metadata: PublishMetadataInput = PublishMetadataInput(),
        allowLoopback: Boolean = false,
    ): NostrEvent {
        if (!isValidSlug(note.id)) {
            throw PublicPublishException("invalid-note", "This note can't be published.")
        }
        if (createdAt < 0 || publishedAt < 0) {
            throw PublicPublishException("invalid-note", "This note can't be published.")
        }
        if (utf8Length(note.body) > MAX_CONTENT_BYTES) {
            throw PublicPublishException("content-too-large", "This note is too large to publish publicly (limit 48 KiB).")
        }
        val normalized = normalizePublishMetadata(metadata, allowLoopback)
        val pubBytes = try {
            Crypto.pubkeyXOnly(identityPriv)
        } catch (e: Exception) {
            throw PublicPublishException("invalid-note", "This note can't be published.")
        }
        val tags = ArrayList<List<String>>()
        tags.add(listOf("d", note.id))
        val title = sanitizeTitle(note.title)
        if (title.isNotEmpty()) tags.add(listOf("title", title))
        if (normalized.summary.isNotEmpty()) tags.add(listOf("summary", normalized.summary))
        if (normalized.image.isNotEmpty()) tags.add(listOf("image", normalized.image))
        tags.add(listOf("published_at", publishedAt.toString()))
        if (normalized.language.isNotEmpty()) {
            tags.add(listOf("L", LANGUAGE_NAMESPACE))
            tags.add(listOf("l", normalized.language, LANGUAGE_NAMESPACE))
        }
        for (tag in sanitizeTags(note.tags)) tags.add(listOf("t", tag))
        val availableRefSlots = maxOf(0, MAX_TOTAL_TAGS - tags.size - 1)
        for (ref in referenceTagsFromBody(note.body, minOf(MAX_REFERENCE_TAGS, availableRefSlots))) {
            tags.add(ref.toList())
        }
        tags.add(listOf("client", CLIENT_TAG))
        if (tags.size > MAX_TOTAL_TAGS) {
            throw PublicPublishException("event-too-large", "The public event has too many tags.")
        }
        val unsigned = NostrEvent(KIND, Hex.encode(pubBytes), createdAt, tags, note.body)
        val id = unsigned.computeId()
        val sig = try {
            Crypto.schnorrSign(Hex.decode(id) ?: throw IllegalStateException("bad id"), identityPriv)
        } catch (e: Exception) {
            throw PublicPublishException("invalid-note", "This note can't be published.")
        }
        val event = unsigned.copy(id = id, sig = Hex.encode(sig))
        if (event.signedJson().toByteArray(Charsets.UTF_8).size > MAX_EVENT_JSON_BYTES) {
            throw PublicPublishException("event-too-large", "The public event is too large (limit 120,000 bytes).")
        }
        return event
    }

    /** NIP-19 naddr TLV order: identifier, relay hints, author, kind. */
    fun encodeNaddr(identifier: String, pubkeyHex: String, kind: Int, relays: List<String> = emptyList()): String? {
        val pubBytes = Hex.decode(pubkeyHex) ?: return null
        if (pubBytes.size != 32) return null
        if (kind < 0) return null
        val payload = ByteArrayOutputStream()
        fun appendTlv(type: Int, value: ByteArray): Boolean {
            if (value.size > 255) return false
            payload.write(type and 0xff)
            payload.write(value.size)
            payload.write(value)
            return true
        }
        if (!appendTlv(0, identifier.toByteArray(Charsets.UTF_8))) return null
        for (relay in relays) {
            val bytes = relay.toByteArray(Charsets.UTF_8)
            if (bytes.isEmpty() || bytes.any { val b = it.toInt() and 0xff; b < 0x21 || b > 0x7e }) return null
            if (!appendTlv(1, bytes)) return null
        }
        if (!appendTlv(2, pubBytes)) return null
        val kindBytes = byteArrayOf(
            ((kind ushr 24) and 0xff).toByte(),
            ((kind ushr 16) and 0xff).toByte(),
            ((kind ushr 8) and 0xff).toByte(),
            (kind and 0xff).toByte(),
        )
        if (!appendTlv(3, kindBytes)) return null
        return Bech32.encode("naddr", payload.toByteArray())
    }

    private fun matchesAddress(event: NostrEvent, pubkeyHex: String, slug: String): Boolean {
        if (event.kind != KIND || event.pubkey != pubkeyHex) return false
        return event.tags.any { it.size >= 2 && it[0] == "d" && it[1] == slug }
    }

    private fun newestEvent(events: List<NostrEvent>): NostrEvent? {
        var best: NostrEvent? = null
        for (event in events) {
            val current = best
            if (current == null) {
                best = event
                continue
            }
            if (event.createdAt > current.createdAt) {
                best = event
            } else if (event.createdAt == current.createdAt && (event.id ?: "") < (current.id ?: "")) {
                best = event
            }
        }
        return best
    }

    private fun readTag(event: NostrEvent, name: String): String? {
        val tag = event.tags.firstOrNull { it.firstOrNull() == name } ?: return null
        return if (tag.size >= 2) tag[1] else null
    }

    private fun readPublishedAt(event: NostrEvent): Long? {
        val value = readTag(event, "published_at") ?: return null
        if (!PUBLISHED_AT.matches(value)) return null
        return value.toLongOrNull()?.takeIf { it >= 0 }
    }

    private fun readLanguage(event: NostrEvent): String? {
        var hasNamespace = false
        var language: String? = null
        for (tag in event.tags) {
            if (tag.isNotEmpty() && tag[0] == "L" && tag.size >= 2 && tag[1] == LANGUAGE_NAMESPACE) hasNamespace = true
            if (tag.size >= 3 && tag[0] == "l" && tag[2] == LANGUAGE_NAMESPACE && isIso6391Language(tag[1])) {
                if (language == null) language = tag[1]
            }
        }
        return if (hasNamespace) language else null
    }

    /** Compares only normalized document content: title, raw body, t tags, and optional metadata. */
    fun isUnchanged(
        note: Note,
        existing: NostrEvent,
        metadataInput: PublishMetadataInput = PublishMetadataInput(),
        allowLoopback: Boolean = false,
    ): Boolean {
        if (existing.content != note.body) return false
        val existingTitle = sanitizeTitle(readTag(existing, "title") ?: "")
        if (sanitizeTitle(note.title) != existingTitle) return false
        val existingTags = sanitizeTags(
            existing.tags.filter { it.size >= 2 && it[0] == "t" }.map { it[1] }
        )
        if (sanitizeTags(note.tags) != existingTags) return false
        val metadata = normalizePublishMetadata(metadataInput, allowLoopback)
        val existingSummary = sanitizeSummary(readTag(existing, "summary") ?: "")
        if (metadata.summary != existingSummary) return false
        val existingImage = (readTag(existing, "image") ?: "").trim()
        if (metadata.image != existingImage) return false
        val existingLanguage = readLanguage(existing) ?: ""
        if (metadata.language != existingLanguage) return false
        return true
    }

    class LookupOutcome(
        val status: Status,
        val event: NostrEvent?,
        val foundRelays: List<String>,
        val outcomes: List<RelayOutcome>,
    ) {
        enum class Status { FOUND, NONE, FAILED }
    }

    private fun emitProgress(handler: ((PublishProgress) -> Unit)?, event: PublishProgress) {
        if (handler == null) return
        try {
            handler(event)
        } catch (e: Exception) {
            // progress listeners must never break publishing
        }
    }

    private suspend fun fetchExistingDocument(
        transport: RelayTransport,
        relays: List<String>,
        pubkeyHex: String,
        slug: String,
    ): LookupOutcome {
        val filter = "{\"kinds\":[${KIND}],\"authors\":[${Json.escape(pubkeyHex)}],\"#d\":[${Json.escape(slug)}]}"
        class RelayLookup(val events: List<NostrEvent>, val error: String?)
        val perRelay = coroutineScope {
            relays.map { relay ->
                async(Dispatchers.IO) {
                    val raw = try {
                        transport.fetch(filter, relay)
                    } catch (e: CancellationException) {
                        throw e
                    } catch (e: Exception) {
                        return@async RelayLookup(emptyList(), e.message ?: e.javaClass.simpleName)
                    }
                    val events = ArrayList<NostrEvent>()
                    for (text in raw) {
                        val event = NostrEvent.parse(text) ?: continue
                        if (!matchesAddress(event, pubkeyHex, slug)) continue
                        if (!event.verify()) continue
                        events.add(event)
                    }
                    RelayLookup(events, null)
                }
            }.awaitAll()
        }
        val outcomes = relays.mapIndexed { index, relay ->
            RelayOutcome(relay, perRelay[index].error == null, perRelay[index].error)
        }
        val answered = relays.indices.filter { perRelay[it].error == null }
        if (answered.isEmpty()) {
            return LookupOutcome(LookupOutcome.Status.FAILED, null, emptyList(), outcomes)
        }
        val flat = ArrayList<NostrEvent>()
        for (index in answered) flat.addAll(perRelay[index].events)
        val winner = newestEvent(flat)
            ?: return LookupOutcome(LookupOutcome.Status.NONE, null, emptyList(), outcomes)
        val winnerId = winner.id ?: ""
        val foundRelays = ArrayList<String>()
        for (index in answered) {
            if (perRelay[index].events.any { (it.id ?: "") == winnerId }) {
                val relay = relays[index]
                if (!foundRelays.contains(relay)) foundRelays.add(relay)
            }
        }
        return LookupOutcome(LookupOutcome.Status.FOUND, winner, foundRelays, outcomes)
    }

    private suspend fun mirrorAll(
        refs: List<Blossom.ImageReference>,
        servers: List<String>,
        identityPriv: ByteArray,
        http: BlossomHttp?,
        nowSec: Long?,
        allowLoopback: Boolean,
        onProgress: ((PublishProgress) -> Unit)?,
    ): List<MediaOutcome> {
        if (refs.isEmpty() || servers.isEmpty()) return emptyList()
        val outcomes = arrayOfNulls<MediaOutcome>(servers.size * refs.size)
        coroutineScope {
            var position = 0
            for (server in servers) {
                for (ref in refs) {
                    val slot = position++
                    emitProgress(onProgress, PublishProgress.Media("start", server, ref.hash))
                    val present = ref.sources.firstOrNull { it.startsWith("$server/") }
                    if (present != null) {
                        emitProgress(onProgress, PublishProgress.Media("ok", server, ref.hash, url = present))
                        outcomes[slot] = MediaOutcome(server = server, sha256 = ref.hash, ok = true, error = null, url = present)
                    } else {
                        launch(Dispatchers.IO) {
                            try {
                                val descriptor = Blossom.mirrorBlobToServer(
                                    serverRaw = server,
                                    sha256 = ref.hash,
                                    sources = ref.sources,
                                    identityPriv = identityPriv,
                                    options = Blossom.RequestOptions(
                                        allowLoopback = allowLoopback,
                                        http = http,
                                        nowSec = nowSec,
                                    ),
                                )
                                emitProgress(onProgress, PublishProgress.Media("ok", server, ref.hash, url = descriptor.url))
                                outcomes[slot] = MediaOutcome(server = server, sha256 = ref.hash, ok = true, error = null, url = descriptor.url)
                            } catch (e: CancellationException) {
                                throw e
                            } catch (e: Exception) {
                                val message = e.message ?: e.javaClass.simpleName
                                emitProgress(onProgress, PublishProgress.Media("error", server, ref.hash, error = message))
                                outcomes[slot] = MediaOutcome(server = server, sha256 = ref.hash, ok = false, error = message, url = null)
                            }
                        }
                    }
                }
            }
        }
        return outcomes.map { it!! }
    }

    /** Publishes a saved note as a NIP-23 public document signed by the app identity key.
     *  Targets the app's configured write relays. The newest existing event for the same
     *  address is fetched first so created_at strictly increases and published_at is kept. */
    suspend fun publish(
        note: Note,
        identityPriv: ByteArray,
        writeRelays: List<String>,
        transport: RelayTransport,
        nowMs: Long,
        metadata: PublishMetadataInput = PublishMetadataInput(),
        mediaServers: List<String> = emptyList(),
        allowLoopback: Boolean = false,
        http: BlossomHttp? = null,
        onProgress: ((PublishProgress) -> Unit)? = null,
    ): PublishResult {
        val relays = ArrayList<String>()
        for (raw in writeRelays) {
            val trimmed = raw.trim()
            if (trimmed.isEmpty() || relays.contains(trimmed)) continue
            relays.add(trimmed)
        }
        if (note.deleted || !isValidSlug(note.id)) {
            return failure("invalid-note", "This note can't be published.")
        }
        if (utf8Length(note.body) > MAX_CONTENT_BYTES) {
            return failure("content-too-large", "This note is too large to publish publicly (limit 48 KiB).")
        }
        if (relays.isEmpty()) {
            return failure("no-relays", "No write relays are configured.")
        }
        val normalizedMetadata: PublishMetadata = try {
            normalizePublishMetadata(metadata, allowLoopback)
        } catch (e: PublicPublishException) {
            return failure(e.code, e.message)
        }
        val pubkeyHex = try {
            Hex.encode(Crypto.pubkeyXOnly(identityPriv))
        } catch (e: Exception) {
            return failure("invalid-note", "This note can't be published.")
        }
        val lookup = fetchExistingDocument(transport, relays, pubkeyHex, note.id)
        emitProgress(onProgress, PublishProgress.LookupDone(lookup.outcomes.size, lookup.status == LookupOutcome.Status.FOUND))
        if (lookup.status == LookupOutcome.Status.FAILED) {
            return failure(
                "lookup-failed",
                "Couldn't check whether this note was already published. Try again.",
                lookup.outcomes,
            )
        }
        val existing = lookup.event
        if (existing != null && isUnchanged(note, existing, metadata, allowLoopback)) {
            val createdAt = existing.createdAt
            val publishedAt = readPublishedAt(existing) ?: maxOf(1L, existing.createdAt)
            val relayHints = lookup.foundRelays.take(MAX_RELAY_HINTS)
            val naddr = encodeNaddr(note.id, pubkeyHex, KIND, relayHints)
                ?: return failure("invalid-note", "This note can't be published.")
            val eventId = existing.id
                ?: return failure("invalid-note", "This note can't be published.")
            return PublishResult(
                ok = true,
                unchanged = true,
                eventJson = existing.signedJson(),
                eventId = eventId,
                d = note.id,
                createdAt = createdAt,
                publishedAt = publishedAt,
                naddr = naddr,
                relayHints = relayHints,
                relays = relayHints.map { RelayOutcome(it, true, null) },
                media = emptyList(),
                code = "",
                message = "",
            )
        }
        val nowSec = maxOf(1L, nowMs / 1000)
        val updatedSec = maxOf(0L, note.updatedAt / 1000)
        val baseCreated = maxOf(nowSec, updatedSec)
        val createdAt = existing?.let { maxOf(baseCreated, it.createdAt + 1) } ?: baseCreated
        val publishedAt = existing?.let { readPublishedAt(it) ?: maxOf(1L, it.createdAt) } ?: nowSec

        val event = try {
            buildEvent(note, identityPriv, createdAt, publishedAt, metadata, allowLoopback)
        } catch (e: PublicPublishException) {
            return failure(e.code, e.message)
        } catch (e: Exception) {
            return failure("invalid-note", "This note can't be published.")
        }

        val eventJson = event.signedJson()
        val outcomes = arrayOfNulls<RelayOutcome>(relays.size)
        coroutineScope {
            relays.forEachIndexed { index, relay ->
                emitProgress(onProgress, PublishProgress.Relay("start", relay))
                launch(Dispatchers.IO) {
                    try {
                        transport.publish(eventJson, relay)
                        emitProgress(onProgress, PublishProgress.Relay("ok", relay))
                        outcomes[index] = RelayOutcome(relay, true, null)
                    } catch (e: CancellationException) {
                        throw e
                    } catch (e: Exception) {
                        val message = e.message ?: e.javaClass.simpleName
                        emitProgress(onProgress, PublishProgress.Relay("error", relay, message))
                        outcomes[index] = RelayOutcome(relay, false, message)
                    }
                }
            }
        }
        val outcomeList = outcomes.map { it!! }
        val acked = outcomeList.filter { it.ok }.map { it.relay }
        if (acked.isEmpty()) {
            return failure("publish-failed", "Couldn't publish to any relay.", outcomeList)
        }
        val relayHints = acked.take(MAX_RELAY_HINTS)
        val naddr = encodeNaddr(note.id, pubkeyHex, KIND, relayHints)
            ?: return failure("invalid-note", "This note can't be published.", outcomeList)
        val eventId = event.id
            ?: return failure("invalid-note", "This note can't be published.", outcomeList)

        val normalizedServers = Blossom.normalizeServerList(mediaServers, Blossom.UrlOptions(allowLoopback))
        val refs = Blossom.extractImageReferences(
            note.body,
            if (normalizedMetadata.image.isNotEmpty()) listOf(normalizedMetadata.image) else emptyList(),
        )
        val media = mirrorAll(
            refs = refs.blossom,
            servers = normalizedServers,
            identityPriv = identityPriv,
            http = http,
            nowSec = nowSec,
            allowLoopback = allowLoopback,
            onProgress = onProgress,
        )

        return PublishResult(
            ok = true,
            unchanged = false,
            eventJson = eventJson,
            eventId = eventId,
            d = note.id,
            createdAt = createdAt,
            publishedAt = publishedAt,
            naddr = naddr,
            relayHints = relayHints,
            relays = outcomeList,
            media = media,
            code = "",
            message = "",
        )
    }

    private fun normalizeMediaOutcomes(raw: List<MediaOutcome>, allowLoopback: Boolean): MutableList<MediaOutcome> {
        val merged = ArrayList<MediaOutcome>()
        val index = HashMap<String, Int>()
        for (outcome in raw) {
            val server = Blossom.normalizeServerList(listOf(outcome.server), Blossom.UrlOptions(allowLoopback)).firstOrNull()
                ?: continue
            if (!SHA64.matches(outcome.sha256)) continue
            val key = server + "|" + outcome.sha256
            if (index.containsKey(key)) continue
            index[key] = merged.size
            val ok = outcome.ok
            merged.add(MediaOutcome(
                server = server,
                sha256 = outcome.sha256,
                ok = ok,
                error = if (ok) null else (outcome.error ?: "failed"),
                url = outcome.url?.takeIf { it.isNotEmpty() },
            ))
        }
        return merged
    }

    /** Retries only the failed relay and media destinations of a successful publish, resending the
     *  exact signed event JSON. Event identity, timestamps, and document coordinate stay unchanged;
     *  relay hints and naddr are recomputed from the merged acknowledged relay set. */
    suspend fun retry(
        eventJson: String,
        previousRelays: List<RelayOutcome>,
        transport: RelayTransport,
        expectedPubkey: String? = null,
        expectedD: String? = null,
        previousMedia: List<MediaOutcome> = emptyList(),
        identityPriv: ByteArray? = null,
        http: BlossomHttp? = null,
        allowLoopback: Boolean = false,
        nowSec: Long? = null,
        onProgress: ((PublishProgress) -> Unit)? = null,
    ): PublishResult {
        val event = NostrEvent.parse(eventJson) ?: return failure("invalid-note", "This note can't be published.")
        val eventId = event.id ?: return failure("invalid-note", "This note can't be published.")
        if (event.kind != KIND || !event.verify()) {
            return failure("invalid-note", "This note can't be published.")
        }
        if (expectedPubkey != null && event.pubkey != expectedPubkey) {
            return failure("invalid-note", "This note can't be published.")
        }
        val d = readTag(event, "d")
        if (d == null || !isValidSlug(d) || (expectedD != null && d != expectedD)) {
            return failure("invalid-note", "This note can't be published.")
        }
        val merged = ArrayList<RelayOutcome>()
        val indexByRelay = HashMap<String, Int>()
        val originalAcked = ArrayList<String>()
        for (outcome in previousRelays) {
            val relay = outcome.relay
            if (relay.isEmpty() || indexByRelay.containsKey(relay)) continue
            indexByRelay[relay] = merged.size
            if (outcome.ok) originalAcked.add(relay)
            merged.add(RelayOutcome(relay, outcome.ok, if (outcome.ok) null else outcome.error))
        }
        if (originalAcked.isEmpty()) {
            return failure("publish-failed", "Couldn't retry this publish.", merged)
        }
        val failed = merged.filter { !it.ok }
        val newlyAcked = ArrayList<String>()
        if (failed.isNotEmpty()) {
            val retried = arrayOfNulls<RelayOutcome>(failed.size)
            coroutineScope {
                failed.forEachIndexed { index, outcome ->
                    emitProgress(onProgress, PublishProgress.Relay("start", outcome.relay))
                    launch(Dispatchers.IO) {
                        try {
                            transport.publish(eventJson, outcome.relay)
                            emitProgress(onProgress, PublishProgress.Relay("ok", outcome.relay))
                            retried[index] = RelayOutcome(outcome.relay, true, null)
                        } catch (e: CancellationException) {
                            throw e
                        } catch (e: Exception) {
                            val message = e.message ?: e.javaClass.simpleName
                            emitProgress(onProgress, PublishProgress.Relay("error", outcome.relay, message))
                            retried[index] = RelayOutcome(outcome.relay, false, message)
                        }
                    }
                }
            }
            for (updated in retried.filterNotNull()) {
                val mergedIndex = indexByRelay[updated.relay]
                if (mergedIndex != null) merged[mergedIndex] = updated
                if (updated.ok) newlyAcked.add(updated.relay)
            }
        }
        val hints = ArrayList<String>()
        for (relay in originalAcked + newlyAcked) {
            if (hints.contains(relay)) continue
            hints.add(relay)
            if (hints.size >= MAX_RELAY_HINTS) break
        }
        val naddr = encodeNaddr(d, event.pubkey, KIND, hints)
            ?: return failure("invalid-note", "This note can't be published.", merged)
        val createdAt = event.createdAt
        val publishedAt = readPublishedAt(event) ?: maxOf(1L, createdAt)

        val media = normalizeMediaOutcomes(previousMedia, allowLoopback)
        val failedMedia = media.filter { !it.ok }
        if (failedMedia.isNotEmpty()) {
            val image = readTag(event, "image") ?: ""
            val refs = Blossom.extractImageReferences(
                event.content,
                if (image.isNotEmpty()) listOf(image) else emptyList(),
            ).blossom
            val byHash = refs.associateBy { it.hash }
            val mediaIndex = HashMap<String, Int>()
            media.forEachIndexed { i, item -> mediaIndex[item.server + "|" + item.sha256] = i }
            val updates = arrayOfNulls<MediaOutcome>(failedMedia.size)
            coroutineScope {
                failedMedia.forEachIndexed { index, outcome ->
                    val ref = byHash[outcome.sha256]
                    if (ref == null) {
                        val message = "No image source is available to mirror."
                        emitProgress(onProgress, PublishProgress.Media("error", outcome.server, outcome.sha256, error = message))
                        updates[index] = outcome.copy(ok = false, error = message, url = null)
                    } else if (identityPriv == null) {
                        val message = "Signing key unavailable."
                        emitProgress(onProgress, PublishProgress.Media("error", outcome.server, outcome.sha256, error = message))
                        updates[index] = outcome.copy(ok = false, error = message, url = null)
                    } else {
                        emitProgress(onProgress, PublishProgress.Media("start", outcome.server, outcome.sha256))
                        val present = ref.sources.firstOrNull { it.startsWith("${outcome.server}/") }
                        if (present != null) {
                            emitProgress(onProgress, PublishProgress.Media("ok", outcome.server, outcome.sha256, url = present))
                            updates[index] = outcome.copy(ok = true, error = null, url = present)
                        } else {
                            launch(Dispatchers.IO) {
                                try {
                                    val descriptor = Blossom.mirrorBlobToServer(
                                        serverRaw = outcome.server,
                                        sha256 = outcome.sha256,
                                        sources = ref.sources,
                                        identityPriv = identityPriv,
                                        options = Blossom.RequestOptions(
                                            allowLoopback = allowLoopback,
                                            http = http,
                                            nowSec = nowSec,
                                        ),
                                    )
                                    emitProgress(onProgress, PublishProgress.Media("ok", outcome.server, outcome.sha256, url = descriptor.url))
                                    updates[index] = MediaOutcome(outcome.server, outcome.sha256, true, null, descriptor.url)
                                } catch (e: CancellationException) {
                                    throw e
                                } catch (e: Exception) {
                                    val message = e.message ?: e.javaClass.simpleName
                                    emitProgress(onProgress, PublishProgress.Media("error", outcome.server, outcome.sha256, error = message))
                                    updates[index] = outcome.copy(ok = false, error = message, url = null)
                                }
                            }
                        }
                    }
                }
            }
            for (updated in updates.filterNotNull()) {
                val at = mediaIndex[updated.server + "|" + updated.sha256]
                if (at != null) media[at] = updated
            }
        }

        return PublishResult(
            ok = true,
            unchanged = false,
            eventJson = eventJson,
            eventId = eventId,
            d = d,
            createdAt = createdAt,
            publishedAt = publishedAt,
            naddr = naddr,
            relayHints = hints,
            relays = merged,
            media = media,
            code = "",
            message = "",
        )
    }
}
