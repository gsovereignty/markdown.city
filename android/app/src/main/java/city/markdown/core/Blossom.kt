package city.markdown.core

import kotlinx.serialization.json.Json as KJ
import kotlinx.serialization.json.JsonArray
import kotlinx.serialization.json.JsonObject
import kotlinx.serialization.json.JsonPrimitive
import kotlinx.serialization.json.intOrNull
import kotlinx.serialization.json.longOrNull
import okhttp3.MediaType.Companion.toMediaTypeOrNull
import okhttp3.OkHttpClient
import okhttp3.Request
import okhttp3.RequestBody.Companion.toRequestBody
import java.io.ByteArrayOutputStream
import java.net.URI
import java.util.Base64
import java.util.Locale
import java.util.concurrent.TimeUnit

/** NIP-B7 / Blossom protocol helpers (docs/PUBLIC_DOCUMENTS_SPEC.md §5.2, BUD-01/02/03/11/13).
 *  Pure core: no UI, no identity storage. Signing uses the caller's identity key. */
object Blossom {
    const val KIND_SERVER_LIST = 10063
    const val AUTH_KIND = 24242
    const val MAX_BLOB_BYTES = 20 * 1024 * 1024
    const val MAX_SERVERS = 16
    const val MAX_SOURCES = 8
    const val MAX_AUTH_SECONDS = 3600L
    const val DEFAULT_AUTH_SECONDS = 300L
    const val MAX_DESCRIPTOR_URL_BYTES = 2048
    const val MAX_MEDIA_URL_BYTES = 4096
    const val MAX_SCANNED_IMAGES = 32

    val ALLOWED_IMAGE_MIME_TYPES = listOf("image/png", "image/jpeg", "image/webp", "image/gif", "image/avif")

    fun mimeExtension(mime: String): String = when (mime) {
        "image/png" -> ".png"
        "image/jpeg" -> ".jpg"
        "image/webp" -> ".webp"
        "image/gif" -> ".gif"
        else -> ".avif"
    }

    private val HEX64 = Regex("^[0-9a-f]{64}$")
    private val HEX64_ANYWHERE = Regex("[0-9a-fA-F]{64}")
    private val MD_IMAGE = Regex("""!\[[^\]]*\]\(\s*<?([^)\s>]+)>?(?:\s+(?:"[^"]*"|'[^']*'|\([^)]*\)))?\s*\)""")

    data class UrlOptions(val allowLoopback: Boolean = false)

    class BlossomError(
        val code: String,
        override val message: String,
        val status: Int? = null,
        val reason: String? = null,
    ) : Exception(message)

    data class HashLocation(val hash: String, val ext: String)

    data class BlobDescriptor(
        val url: String,
        val sha256: String,
        val size: Long,
        val type: String,
        val uploaded: Long,
    )

    data class BlobFetchResult(val bytes: ByteArray, val mime: String, val url: String) {
        // ByteArray equality is identity-based; data-class default is intentional for copies.
        override fun equals(other: Any?): Boolean {
            if (this === other) return true
            if (other !is BlobFetchResult) return false
            return mime == other.mime && url == other.url && bytes.contentEquals(other.bytes)
        }
        override fun hashCode(): Int = (bytes.contentHashCode() * 31 + mime.hashCode()) * 31 + url.hashCode()
    }

    data class AuthOptions(
        val sha256: String? = null,
        val server: String? = null,
        val action: String? = "upload",
        val nowSec: Long? = null,
        val expirationSec: Long? = null,
        val allowLoopback: Boolean = false,
    )

    data class RequestOptions(
        val allowLoopback: Boolean = false,
        val http: BlossomHttp? = null,
        val nowSec: Long? = null,
        val expirationSec: Long? = null,
        val timeoutMs: Long = 30_000L,
    )

    data class ImageReference(val hash: String, var ext: String, val sources: MutableList<String>)

    data class ExtractedImageReferences(val blossom: List<ImageReference>, val nonBlossom: List<String>)

    data class UploadedImage(
        val url: String,
        val sha256: String,
        val size: Long,
        val type: String,
        val uploaded: Long,
        val server: String,
    )

    // MARK: server URL validation

    private fun isLoopbackHost(host: String): Boolean {
        val h = host.lowercase(Locale.ROOT)
        return h == "localhost" || h == "127.0.0.1" || h == "[::1]" || h == "::1"
    }

    private fun isPublicClearnetHost(host: String): Boolean {
        if (host.isEmpty()) return false
        val h = host.lowercase(Locale.ROOT)
        if (h.contains(":")) return false
        if (h == "localhost" || h.endsWith(".local") || h.endsWith(".onion") || h.endsWith(".i2p") || h.endsWith(".localhost")) return false
        if (h == "0.0.0.0" || h.startsWith("127.") || h.startsWith("10.") || h.startsWith("192.168.") || h.startsWith("169.254.")) return false
        if (h.startsWith("172.")) {
            val parts = h.split(".")
            if (parts.size == 4) {
                val second = parts[1].toIntOrNull()
                if (second != null && second in 16..31) return false
            }
        }
        return true
    }

    private fun parseUri(raw: String): URI? = try {
        URI(raw)
    } catch (e: Exception) {
        null
    }

    private fun hostOf(uri: URI): String? = uri.host?.takeIf { it.isNotEmpty() }?.lowercase(Locale.ROOT)

    private fun isDefaultPort(scheme: String, port: Int): Boolean =
        (scheme == "https" && port == 443) || (scheme == "http" && port == 80)

    private fun originOf(scheme: String, host: String, port: Int): String {
        val hostPart = if (host.contains(":") && !host.startsWith("[")) "[$host]" else host
        val portPart = if (port == -1 || isDefaultPort(scheme, port)) "" else ":$port"
        return "$scheme://$hostPart$portPart"
    }

    /** Validates and canonicalizes a Blossom server root URL (no path, query, fragment, or credentials). */
    fun normalizeServerURL(raw: String?, options: UrlOptions = UrlOptions()): String? {
        if (raw == null) return null
        val trimmed = raw.trim()
        if (trimmed.isEmpty() || trimmed.any { it.isWhitespace() } || trimmed.length > MAX_DESCRIPTOR_URL_BYTES) return null
        val uri = parseUri(trimmed) ?: return null
        if (uri.userInfo != null) return null
        val path = uri.rawPath ?: ""
        if (path != "" && path != "/") return null
        if (uri.rawQuery != null || uri.rawFragment != null) return null
        val scheme = uri.scheme?.lowercase(Locale.ROOT) ?: return null
        val host = hostOf(uri) ?: return null
        val port = uri.port
        if (port != -1 && port !in 1..65535) return null
        return when (scheme) {
            "https" -> {
                if (isPublicClearnetHost(host)) originOf(scheme, host, port)
                else if (options.allowLoopback && isLoopbackHost(host)) originOf(scheme, host, port)
                else null
            }
            "http" -> if (options.allowLoopback && isLoopbackHost(host)) originOf(scheme, host, port) else null
            else -> null
        }
    }

    fun normalizeServerList(values: List<String>, options: UrlOptions = UrlOptions()): List<String> {
        val out = ArrayList<String>()
        for (raw in values) {
            val normalized = normalizeServerURL(raw, options) ?: continue
            if (out.contains(normalized)) continue
            out.add(normalized)
            if (out.size >= MAX_SERVERS) break
        }
        return out
    }

    /** BUD-03 hash discovery: the last 64-hex occurrence in the URL pathname. */
    fun extractHash(raw: String?): HashLocation? {
        if (raw == null) return null
        val trimmed = raw.trim()
        if (trimmed.isEmpty()) return null
        val uri = parseUri(trimmed) ?: return null
        val path = uri.rawPath ?: return null
        if (path.isEmpty()) return null
        val matches = HEX64_ANYWHERE.findAll(path).toList()
        if (matches.isEmpty()) return null
        val last = matches.last()
        val hash = last.value.lowercase(Locale.ROOT)
        val remainder = path.substring(last.range.last + 1)
        val ext = if (Regex("^\\.[a-z0-9]{1,8}$", RegexOption.IGNORE_CASE).matches(remainder)) remainder.lowercase(Locale.ROOT) else ""
        return HashLocation(hash, ext)
    }

    /** Validates an image URL received from untrusted document content for fetching/display. */
    fun isAllowedMediaURL(raw: String?, options: UrlOptions = UrlOptions()): Boolean {
        if (raw == null) return false
        val trimmed = raw.trim()
        if (trimmed.isEmpty() || trimmed.length > MAX_MEDIA_URL_BYTES) return false
        val uri = parseUri(trimmed) ?: return false
        if (uri.userInfo != null) return false
        val scheme = uri.scheme?.lowercase(Locale.ROOT) ?: return false
        val host = hostOf(uri) ?: return false
        return when (scheme) {
            "https" -> if (isPublicClearnetHost(host)) true else options.allowLoopback && isLoopbackHost(host)
            "http" -> options.allowLoopback && isLoopbackHost(host)
            else -> false
        }
    }

    // MARK: MIME allowlist

    fun isAllowedImageMime(value: String?): Boolean =
        value != null && ALLOWED_IMAGE_MIME_TYPES.contains(value.lowercase(Locale.ROOT))

    fun normalizeImageMime(value: String?): String? {
        if (value == null) return null
        val base = value.substringBefore(';').trim().lowercase(Locale.ROOT)
        return if (ALLOWED_IMAGE_MIME_TYPES.contains(base)) base else null
    }

    /** Sniffs magic bytes for the allowlisted raster image types; SVG and other types return null. */
    fun detectImageMime(bytes: ByteArray?): String? {
        if (bytes == null || bytes.size < 4) return null
        if (bytes.size >= 8 &&
            bytes[0] == 0x89.toByte() && bytes[1] == 0x50.toByte() && bytes[2] == 0x4e.toByte() && bytes[3] == 0x47.toByte() &&
            bytes[4] == 0x0d.toByte() && bytes[5] == 0x0a.toByte() && bytes[6] == 0x1a.toByte() && bytes[7] == 0x0a.toByte()
        ) return "image/png"
        if (bytes.size >= 3 && bytes[0] == 0xff.toByte() && bytes[1] == 0xd8.toByte() && bytes[2] == 0xff.toByte()) return "image/jpeg"
        if (bytes.size >= 6) {
            val head = String(bytes, 0, 6, Charsets.ISO_8859_1)
            if (head == "GIF87a" || head == "GIF89a") return "image/gif"
        }
        if (bytes.size >= 12) {
            val riff = String(bytes, 0, 4, Charsets.ISO_8859_1)
            val webp = String(bytes, 8, 4, Charsets.ISO_8859_1)
            if (riff == "RIFF" && webp == "WEBP") return "image/webp"
            val ftyp = String(bytes, 4, 4, Charsets.ISO_8859_1)
            if (ftyp == "ftyp") {
                val brand = String(bytes, 8, 4, Charsets.ISO_8859_1)
                if (brand == "avif" || brand == "avis") return "image/avif"
            }
        }
        return null
    }

    fun validateImageUpload(bytes: ByteArray?, declaredMime: String?): String {
        if (bytes == null || bytes.isEmpty()) throw BlossomError("empty", "The image file is empty.")
        if (bytes.size > MAX_BLOB_BYTES) throw BlossomError("too-large", "The image is larger than the 20 MiB limit.")
        val declared = normalizeImageMime(declaredMime)
            ?: throw BlossomError("invalid-type", "Unsupported image type. Use PNG, JPEG, WebP, GIF, or AVIF.")
        val detected = detectImageMime(bytes)
            ?: throw BlossomError("invalid-type", "The file content is not a supported image (PNG, JPEG, WebP, GIF, or AVIF).")
        if (detected != declared) throw BlossomError("invalid-type", "The file content does not match its declared image type.")
        return detected
    }

    // MARK: kind 10063 server lists

    private fun signEvent(kind: Int, pubHex: String, createdAt: Long, tags: List<List<String>>, content: String, identityPriv: ByteArray): NostrEvent {
        var event = NostrEvent(kind = kind, pubkey = pubHex, createdAt = createdAt, tags = tags, content = content)
        val id = event.computeId()
        val idBytes = Hex.decode(id) ?: throw BlossomError("invalid-server", "Could not sign the server list event.")
        val sig = Crypto.schnorrSign(idBytes, identityPriv)
        event = event.copy(id = id, sig = Hex.encode(sig))
        return event
    }

    fun makeSignedServerListEvent(
        servers: List<String>,
        identityPriv: ByteArray,
        identityPubHex: String,
        createdAt: Long,
        options: UrlOptions = UrlOptions(),
    ): NostrEvent {
        val normalized = normalizeServerList(servers, options)
        if (normalized.isEmpty()) throw BlossomError("empty", "Add at least one valid Blossom server URL.")
        if (normalized.size != servers.size) {
            val validCount = servers.count { normalizeServerURL(it, options) != null }
            if (validCount != servers.size) throw BlossomError("invalid-server", "One or more Blossom server URLs are invalid.")
        }
        if (createdAt < 0) throw BlossomError("invalid-server", "Invalid server list timestamp.")
        val tags = normalized.map { listOf("server", it) }
        return signEvent(KIND_SERVER_LIST, identityPubHex, createdAt, tags, "", identityPriv)
    }

    /** Parses a BUD-03 kind-10063 server list in priority order. Callers still verify event author. */
    fun parseServerListEvent(event: NostrEvent?, options: UrlOptions = UrlOptions()): List<String>? {
        if (event == null || event.kind != KIND_SERVER_LIST || !event.verify()) return null
        if (event.pubkey.length != 64) return null
        val out = ArrayList<String>()
        for (tag in event.tags) {
            if (tag.size < 2 || tag[0] != "server") continue
            val normalized = normalizeServerURL(tag[1], options) ?: continue
            if (out.contains(normalized)) continue
            out.add(normalized)
            if (out.size >= MAX_SERVERS) break
        }
        return out
    }

    // MARK: BUD-11 kind 24242 authorization

    fun makeBlossomAuthEvent(identityPriv: ByteArray, options: AuthOptions = AuthOptions()): NostrEvent {
        val nowSec = maxOf(0L, options.nowSec ?: (System.currentTimeMillis() / 1000))
        val requested = options.expirationSec ?: DEFAULT_AUTH_SECONDS
        val lifespan = minOf(maxOf(requested, 1L), MAX_AUTH_SECONDS)
        val action = (options.action ?: "upload").trim().ifEmpty { "upload" }
        val tags = ArrayList<List<String>>()
        tags.add(listOf("t", action))
        tags.add(listOf("expiration", (nowSec + lifespan).toString()))
        val sha = options.sha256?.lowercase(Locale.ROOT)
        if (sha != null) {
            if (!HEX64.matches(sha)) throw BlossomError("invalid-url", "Invalid blob hash for Blossom authorization.")
            tags.add(listOf("x", sha))
        }
        val serverRaw = options.server
        if (serverRaw != null) {
            val normalized = normalizeServerURL(serverRaw, UrlOptions(options.allowLoopback))
                ?: throw BlossomError("invalid-server", "Invalid Blossom server URL.")
            val uri = parseUri(normalized)
            val host = (uri?.host ?: normalized).lowercase(Locale.ROOT)
            val port = uri?.port ?: -1
            val scheme = uri?.scheme?.lowercase(Locale.ROOT) ?: "https"
            val hostTag = if (port != -1 && !isDefaultPort(scheme, port)) "$host:$port" else host
            tags.add(listOf("server", hostTag))
        }
        val capitalized = action.substring(0, 1).uppercase(Locale.ROOT) + action.substring(1)
        val content = if (sha != null) "$capitalized $sha" else capitalized
        val pubHex = Hex.encode(Crypto.pubkeyXOnly(identityPriv))
        return signEvent(AUTH_KIND, pubHex, nowSec, tags, content, identityPriv)
    }

    fun base64UrlNoPadding(bytes: ByteArray): String = Base64.getUrlEncoder().withoutPadding().encodeToString(bytes)

    fun makeBlossomAuthHeader(identityPriv: ByteArray, options: AuthOptions = AuthOptions()): String {
        val event = makeBlossomAuthEvent(identityPriv, options)
        return "Nostr " + base64UrlNoPadding(event.signedJson().toByteArray(Charsets.UTF_8))
    }

    // MARK: Blob descriptors

    fun parseBlobDescriptor(input: Any?, options: UrlOptions = UrlOptions()): BlobDescriptor? {
        val obj: JsonObject = when (input) {
            is JsonObject -> input
            is String -> try {
                KJ.parseToJsonElement(input) as? JsonObject ?: return null
            } catch (e: Exception) {
                return null
            }
            else -> return null
        }
        val url = (obj["url"] as? JsonPrimitive)?.takeIf { it.isString }?.content ?: return null
        if (url.isEmpty() || url.length > MAX_DESCRIPTOR_URL_BYTES) return null
        if (!isAllowedMediaURL(url, options)) return null
        val sha = (obj["sha256"] as? JsonPrimitive)?.takeIf { it.isString }?.content ?: return null
        if (!HEX64.matches(sha)) return null
        val sizePrim = obj["size"] as? JsonPrimitive ?: return null
        if (sizePrim.isString) return null
        val size = sizePrim.longOrNull ?: return null
        if (size < 0 || size > MAX_BLOB_BYTES) return null
        val type = (obj["type"] as? JsonPrimitive)?.takeIf { it.isString }?.content ?: return null
        val mime = normalizeImageMime(type) ?: return null
        val uploadedPrim = obj["uploaded"] as? JsonPrimitive ?: return null
        if (uploadedPrim.isString) return null
        val uploaded = uploadedPrim.longOrNull ?: return null
        if (uploaded < 0) return null
        return BlobDescriptor(url = url, sha256 = sha, size = size, type = mime, uploaded = uploaded)
    }

    private fun statusErrorCode(status: Int): String = when (status) {
        401, 403 -> "unauthorized"
        402 -> "payment-required"
        413 -> "too-large"
        415 -> "unsupported"
        429 -> "rate-limited"
        else -> "http"
    }

    private fun responseReason(response: BlossomHttpResponse): String {
        val header = response.header("x-reason")
        if (header != null && header.trim().isNotEmpty()) return header.trim().take(200)
        val text = response.text().trim()
        return if (text.isNotEmpty()) text.take(200) else ""
    }

    private fun serverError(response: BlossomHttpResponse, reason: String, action: String): BlossomError {
        val code = statusErrorCode(response.status)
        val detail = if (reason.isNotEmpty()) ": $reason" else ""
        return BlossomError(code, "Blossom $action failed (${response.status})$detail", response.status, reason)
    }

    private fun execute(http: BlossomHttp?, request: BlossomHttpRequest, timeoutMs: Long): BlossomHttpResponse {
        val impl = http ?: OkHttpBlossomHttp.instance
        return try {
            impl.execute(request, timeoutMs)
        } catch (e: BlossomError) {
            throw e
        } catch (e: Exception) {
            throw BlossomError("network", "Could not reach the Blossom server: " + (e.message ?: e.javaClass.simpleName))
        }
    }

    private fun authForUpload(identityPriv: ByteArray, sha256: String, server: String, options: RequestOptions, action: String): String =
        makeBlossomAuthHeader(identityPriv, AuthOptions(
            sha256 = sha256,
            server = server,
            action = action,
            nowSec = options.nowSec,
            expirationSec = options.expirationSec,
            allowLoopback = options.allowLoopback,
        ))

    private fun allowedMethodsFromResponse(response: BlossomHttpResponse): Set<String>? {
        val raw = response.header("allow") ?: response.header("access-control-allow-methods") ?: return null
        val methods = raw.split(",")
            .map { it.trim().uppercase(Locale.ROOT) }
            .filter { token -> token.isNotEmpty() && token.all { it in 'A'..'Z' } }
            .toSet()
        return methods.ifEmpty { null }
    }

    /** BUD-01/13: discovers supported methods with an unauthenticated OPTIONS /<sha256> probe. */
    private fun discoverAllowedMethods(server: String, sha256: String, http: BlossomHttp?, timeoutMs: Long): Set<String>? {
        return try {
            val response = execute(
                http,
                BlossomHttpRequest(method = "OPTIONS", url = "$server/$sha256", headers = emptyMap(), body = null),
                minOf(timeoutMs, 5000L),
            )
            allowedMethodsFromResponse(response)
        } catch (e: Exception) {
            null
        }
    }

    private fun uploadValidatedImage(
        server: String,
        bytes: ByteArray,
        mime: String,
        sha256: String,
        identityPriv: ByteArray,
        options: RequestOptions,
        timeoutMs: Long,
        methods: Set<String>?,
    ): BlobDescriptor {
        val ext = mimeExtension(mime)
        val auth = authForUpload(identityPriv, sha256, server, options, "upload")

        fun attempt(url: String): BlossomHttpResponse = execute(
            options.http,
            BlossomHttpRequest(
                method = "PUT",
                url = url,
                headers = mapOf("Authorization" to auth, "Content-Type" to mime),
                body = bytes,
            ),
            timeoutMs,
        )

        val canUsePath = methods == null || methods.contains("PUT")
        var response: BlossomHttpResponse
        if (canUsePath) {
            response = attempt("$server/$sha256")
            if (response.status == 404 || response.status == 405 || response.status == 501) {
                response = attempt("$server/upload")
            }
        } else {
            response = attempt("$server/upload")
        }
        if (!response.ok) {
            throw serverError(response, responseReason(response), "upload")
        }
        val text = response.text().trim()
        val descriptor: BlobDescriptor
        if (text.isNotEmpty()) {
            descriptor = parseBlobDescriptor(text, UrlOptions(options.allowLoopback))
                ?: throw BlossomError("invalid-response", "The Blossom server returned an invalid blob descriptor.")
        } else {
            val uploaded = maxOf(1L, options.nowSec ?: (System.currentTimeMillis() / 1000))
            descriptor = BlobDescriptor(url = "$server/$sha256$ext", sha256 = sha256, size = bytes.size.toLong(), type = mime, uploaded = uploaded)
        }
        if (descriptor.sha256 != sha256) throw BlossomError("hash-mismatch", "The Blossom server returned a different blob hash.")
        if (descriptor.size != bytes.size.toLong()) throw BlossomError("invalid-response", "The Blossom server returned an unexpected blob size.")
        return descriptor
    }

    /** Uploads validated image bytes using OPTIONS capability discovery, BUD-13 PUT /<sha256>, then legacy BUD-02 PUT /upload. */
    suspend fun uploadImageToServer(
        serverRaw: String,
        bytes: ByteArray,
        declaredMime: String?,
        identityPriv: ByteArray,
        options: RequestOptions = RequestOptions(),
    ): BlobDescriptor {
        val server = normalizeServerURL(serverRaw, UrlOptions(options.allowLoopback))
            ?: throw BlossomError("invalid-server", "That Blossom server URL isn't valid.")
        val mime = validateImageUpload(bytes, declaredMime)
        val sha256 = Hex.encode(Crypto.sha256(bytes))
        val timeoutMs = options.timeoutMs
        val methods = discoverAllowedMethods(server, sha256, options.http, timeoutMs)
        return uploadValidatedImage(server, bytes, mime, sha256, identityPriv, options, timeoutMs, methods)
    }

    private fun readResponseBytes(response: BlossomHttpResponse, maxBytes: Int): ByteArray {
        val declared = response.header("content-length")
        if (declared != null) {
            val parsed = declared.trim().toLongOrNull()
            if (parsed != null && parsed > maxBytes) throw BlossomError("too-large", "The image is larger than the 20 MiB limit.")
        }
        val body = response.body
        if (body.size > maxBytes) throw BlossomError("too-large", "The image is larger than the 20 MiB limit.")
        return body
    }

    /** Fetches image bytes over HTTPS (loopback HTTP only in tests), verifies MIME magic and SHA-256. */
    suspend fun fetchVerifiedBlob(
        url: String,
        expectedSha256: String,
        options: RequestOptions = RequestOptions(),
    ): BlobFetchResult {
        val trimmed = url.trim()
        if (!isAllowedMediaURL(trimmed, UrlOptions(options.allowLoopback))) {
            throw BlossomError("invalid-url", "The image address isn't a secure Blossom URL.")
        }
        val expected = expectedSha256.lowercase(Locale.ROOT)
        if (!HEX64.matches(expected)) throw BlossomError("invalid-url", "Invalid expected blob hash.")
        val response = execute(
            options.http,
            BlossomHttpRequest(
                method = "GET",
                url = trimmed,
                headers = mapOf("Accept" to ALLOWED_IMAGE_MIME_TYPES.joinToString(", ")),
                body = null,
            ),
            options.timeoutMs,
        )
        if (!response.ok) throw serverError(response, responseReason(response), "download")
        val declared = response.header("content-type")
        val declaredMime = if (declared != null) normalizeImageMime(declared) else null
        if (declared != null && declared.trim().isNotEmpty() && declaredMime == null) {
            throw BlossomError("invalid-type", "The image response has an unsupported content type.")
        }
        val bytes = readResponseBytes(response, MAX_BLOB_BYTES)
        if (bytes.isEmpty()) throw BlossomError("empty", "The image response was empty.")
        val detected = detectImageMime(bytes)
            ?: throw BlossomError("invalid-type", "The downloaded file is not a supported image.")
        if (declaredMime != null && declaredMime != detected) {
            throw BlossomError("invalid-type", "The image content does not match its declared type.")
        }
        val actual = Hex.encode(Crypto.sha256(bytes))
        if (actual != expected) throw BlossomError("hash-mismatch", "The downloaded image failed its SHA-256 integrity check.")
        return BlobFetchResult(bytes = bytes, mime = detected, url = trimmed)
    }

    /** Mirrors a blob to a Blossom server: BUD-13 POST /<sha256> with source references, then
     *  verified fetch + PUT fallback. */
    suspend fun mirrorBlobToServer(
        serverRaw: String,
        sha256: String,
        sources: List<String>,
        identityPriv: ByteArray,
        options: RequestOptions = RequestOptions(),
    ): BlobDescriptor {
        val server = normalizeServerURL(serverRaw, UrlOptions(options.allowLoopback))
            ?: throw BlossomError("invalid-server", "That Blossom server URL isn't valid.")
        val expected = sha256.lowercase(Locale.ROOT)
        if (!HEX64.matches(expected)) throw BlossomError("invalid-url", "Invalid blob hash for mirroring.")
        val auth = authForUpload(identityPriv, expected, server, options, "upload")
        val validSources = ArrayList<String>()
        for (source in sources) {
            val trimmed = source.trim()
            if (trimmed.isEmpty() || !isAllowedMediaURL(trimmed, UrlOptions(options.allowLoopback))) continue
            if (validSources.contains(trimmed)) continue
            validSources.add(trimmed)
            if (validSources.size >= MAX_SOURCES) break
        }
        val timeoutMs = options.timeoutMs
        val methods = discoverAllowedMethods(server, expected, options.http, timeoutMs)
        val canPostMirror = methods == null || methods.contains("POST")
        var lastError: BlossomError? = null
        if (validSources.isNotEmpty() && canPostMirror) {
            try {
                val response = execute(
                    options.http,
                    BlossomHttpRequest(
                        method = "POST",
                        url = "$server/$expected",
                        headers = mapOf("Authorization" to auth, "Content-Type" to "text/plain"),
                        body = (validSources.joinToString("\n") + "\n").toByteArray(Charsets.UTF_8),
                    ),
                    options.timeoutMs,
                )
                if (response.ok) {
                    val text = response.text().trim()
                    if (text.isNotEmpty()) {
                        val descriptor = parseBlobDescriptor(text, UrlOptions(options.allowLoopback))
                        if (descriptor != null && descriptor.sha256 == expected) return descriptor
                        throw BlossomError("invalid-response", "The Blossom server returned an invalid mirror descriptor.")
                    }
                    val uploaded = maxOf(1L, options.nowSec ?: (System.currentTimeMillis() / 1000))
                    return BlobDescriptor(url = "$server/$expected", sha256 = expected, size = 0L, type = "image/png", uploaded = uploaded)
                }
                lastError = serverError(response, responseReason(response), "mirror")
            } catch (e: BlossomError) {
                lastError = e
            } catch (e: Exception) {
                lastError = BlossomError("network", "Could not reach the Blossom server.")
            }
        }
        for (source in validSources) {
            try {
                val blob = fetchVerifiedBlob(source, expected, options)
                return uploadValidatedImage(server, blob.bytes, blob.mime, expected, identityPriv, options, timeoutMs, methods)
            } catch (e: BlossomError) {
                lastError = e
            }
        }
        throw lastError ?: BlossomError("network", "Mirroring requires at least one valid source URL.")
    }

    // MARK: image reference extraction

    /** Extracts bounded Markdown image URLs and separates hash-addressed Blossom images from others. */
    fun extractImageReferences(body: String, extraUrls: List<String> = emptyList()): ExtractedImageReferences {
        val urls = ArrayList<String>()
        fun push(raw: String) {
            val trimmed = raw.trim()
            if (trimmed.isEmpty() || urls.contains(trimmed)) return
            if (urls.size >= MAX_SCANNED_IMAGES) return
            urls.add(trimmed)
        }
        var count = 0
        for (match in MD_IMAGE.findAll(body)) {
            push(match.groupValues[1])
            count++
            if (urls.size >= MAX_SCANNED_IMAGES || count > MAX_SCANNED_IMAGES * 4) break
        }
        for (extra in extraUrls) push(extra)
        val byHash = LinkedHashMap<String, ImageReference>()
        val blossom = ArrayList<ImageReference>()
        val nonBlossom = ArrayList<String>()
        for (url in urls) {
            val loc = extractHash(url)
            if (loc != null && isAllowedMediaURL(url, UrlOptions(allowLoopback = true))) {
                val existing = byHash[loc.hash]
                if (existing != null) {
                    if (!existing.sources.contains(url)) existing.sources.add(url)
                    if (existing.ext.isEmpty() && loc.ext.isNotEmpty()) existing.ext = loc.ext
                } else {
                    val entry = ImageReference(loc.hash, loc.ext, mutableListOf(url))
                    byHash[loc.hash] = entry
                    blossom.add(entry)
                }
            } else {
                nonBlossom.add(url)
            }
        }
        return ExtractedImageReferences(blossom = blossom, nonBlossom = nonBlossom)
    }

    fun isConfigured(servers: List<String>, options: UrlOptions = UrlOptions()): Boolean =
        normalizeServerList(servers, options).isNotEmpty()

    /** Uploads validated image bytes to the first working configured Blossom server. */
    suspend fun uploadToAnyServer(
        servers: List<String>,
        bytes: ByteArray,
        declaredMime: String?,
        identityPriv: ByteArray,
        filename: String? = null,
        options: RequestOptions = RequestOptions(),
    ): UploadedImage {
        val usable = normalizeServerList(servers, UrlOptions(options.allowLoopback))
        if (usable.isEmpty()) {
            throw BlossomError("not-configured", "No Blossom media servers are configured. Add an HTTPS Blossom server in Settings before uploading images.")
        }
        val errors = ArrayList<String>()
        for (server in usable) {
            try {
                val descriptor = uploadImageToServer(
                    server,
                    bytes,
                    declaredMime,
                    identityPriv,
                    options.copy(nowSec = options.nowSec ?: (System.currentTimeMillis() / 1000)),
                )
                return UploadedImage(
                    url = descriptor.url,
                    sha256 = descriptor.sha256,
                    size = descriptor.size,
                    type = descriptor.type,
                    uploaded = descriptor.uploaded,
                    server = server,
                )
            } catch (e: Exception) {
                errors.add("$server: ${e.message ?: e.javaClass.simpleName}")
            }
        }
        val label = if (filename != null) " $filename" else ""
        throw BlossomError("network", "Could not upload the image$label to any configured Blossom server (${errors.joinToString("; ")}).")
    }
}

/** HTTP request/response abstraction for Blossom calls so unit tests can inject deterministic fakes. */
data class BlossomHttpRequest(
    val method: String,
    val url: String,
    val headers: Map<String, String>,
    val body: ByteArray? = null,
)

class BlossomHttpResponse(
    val status: Int,
    val headers: Map<String, String>,
    val body: ByteArray,
) {
    val ok: Boolean get() = status in 200..299

    fun header(name: String): String? {
        val key = name.lowercase(Locale.ROOT)
        for ((k, v) in headers) if (k.lowercase(Locale.ROOT) == key) return v
        return null
    }

    fun text(): String = body.toString(Charsets.UTF_8)
}

interface BlossomHttp {
    fun execute(request: BlossomHttpRequest, timeoutMs: Long): BlossomHttpResponse
}

/** Production OkHttp implementation used by the Android app (credentials are never sent). */
class OkHttpBlossomHttp : BlossomHttp {
    private val client: OkHttpClient = OkHttpClient.Builder()
        .followRedirects(false)
        .followSslRedirects(false)
        .build()

    override fun execute(request: BlossomHttpRequest, timeoutMs: Long): BlossomHttpResponse {
        val builder = Request.Builder().url(request.url)
        for ((k, v) in request.headers) builder.header(k, v)
        val contentType = request.headers["Content-Type"]?.toMediaTypeOrNull()
        val method = request.method.uppercase(Locale.ROOT)
        val body = request.body
        when (method) {
            "GET", "HEAD" -> builder.method(method, null)
            else -> builder.method(method, (body ?: ByteArray(0)).toRequestBody(contentType))
        }
        val call = client.newCall(builder.build())
        call.timeout().timeout(timeoutMs, TimeUnit.MILLISECONDS)
        try {
            call.execute().use { response ->
                val declaredLength = response.header("Content-Length")?.trim()?.toLongOrNull()
                if (declaredLength != null && declaredLength > Blossom.MAX_BLOB_BYTES) {
                    throw Blossom.BlossomError("too-large", "The image is larger than the 20 MiB limit.")
                }
                val out = ByteArrayOutputStream()
                response.body?.byteStream()?.use { input ->
                    val buffer = ByteArray(64 * 1024)
                    while (true) {
                        val read = input.read(buffer)
                        if (read < 0) break
                        if (out.size() + read > Blossom.MAX_BLOB_BYTES) {
                            throw Blossom.BlossomError("too-large", "The image is larger than the 20 MiB limit.")
                        }
                        out.write(buffer, 0, read)
                    }
                }
                val headers = LinkedHashMap<String, String>()
                for (name in response.headers.names()) {
                    headers[name] = response.header(name) ?: ""
                }
                return BlossomHttpResponse(response.code, headers, out.toByteArray())
            }
        } catch (e: Blossom.BlossomError) {
            throw e
        }
    }

    companion object {
        val instance: OkHttpBlossomHttp by lazy { OkHttpBlossomHttp() }
    }
}
