package city.markdown.core

import kotlinx.coroutines.runBlocking
import org.junit.Assert.assertEquals
import org.junit.Assert.assertFalse
import org.junit.Assert.assertNotNull
import org.junit.Assert.assertNull
import org.junit.Assert.assertTrue
import org.junit.Test
import java.util.Base64

class FakeBlossomHttp(handler: (BlossomHttpRequest) -> BlossomHttpResponse) : BlossomHttp {
    val calls = ArrayList<BlossomHttpRequest>()
    private val handler = handler
    override fun execute(request: BlossomHttpRequest, timeoutMs: Long): BlossomHttpResponse {
        calls.add(request)
        return handler(request)
    }
}

private fun response(status: Int, body: String = "", headers: Map<String, String> = emptyMap()): BlossomHttpResponse =
    BlossomHttpResponse(status, headers, body.toByteArray(Charsets.UTF_8))

private fun responseBytes(status: Int, body: ByteArray, headers: Map<String, String> = emptyMap()): BlossomHttpResponse =
    BlossomHttpResponse(status, headers, body)

class BlossomTest {
    private val priv = ByteArray(32) { 0x22 }
    private val pub = "466d7fcae563e5cb09a0d1870bb580344804617879a14949cf22285f1bae3f27"
    private val listId = "88b953a99ad60ca34431701051c6959925caf4214d5bd8138501cad6f7374ae0"
    private val listSig = "8482e85f7b093e677333e38ed53f616e0e7d039fc686be4b37abc418dc85df71c564a1b5679dfa451f3cbf5a2d3130d18c4cf19118962a556004eafbe2f3ce4f"
    private val authId = "b3b080a3113993e254ae2de836d81c9ec7613da1c6c0a9088bacae62a8208f23"
    private val authSig = "f373b3bfeb29a048c5822388e49d9bd539e47a9e514ad79bb00f1451b94816c8412839a169c1e32f1a73eb0883c4a03573ebd8bfab0d2ee30588dc5fda002f6b"

    private val png = byteArrayOf(0x89.toByte(), 0x50, 0x4e, 0x47, 0x0d, 0x0a, 0x1a, 0x0a, 0, 0, 0, 1)
    private val jpeg = byteArrayOf(0xff.toByte(), 0xd8.toByte(), 0xff.toByte(), 0xe0.toByte(), 0, 1)
    private val gif = "GIF89a1234".toByteArray(Charsets.UTF_8)
    private val webp = "RIFF".toByteArray(Charsets.UTF_8) + byteArrayOf(0, 0, 0, 0) + "WEBP".toByteArray(Charsets.UTF_8)
    private val avif = byteArrayOf(0, 0, 0, 24) + "ftyp".toByteArray(Charsets.UTF_8) + "avif".toByteArray(Charsets.UTF_8)
    private val svg = "<svg xmlns=\"http://www.w3.org/2000/svg\"></svg>".toByteArray(Charsets.UTF_8)

    private fun shaOf(bytes: ByteArray): String = Hex.encode(Crypto.sha256(bytes))

    private fun descriptorJson(server: String, bytes: ByteArray, mime: String): String {
        val sha = shaOf(bytes)
        val ext = Blossom.mimeExtension(mime)
        return "{\"url\":\"$server/$sha$ext\",\"sha256\":\"$sha\",\"size\":${bytes.size},\"type\":\"$mime\",\"uploaded\":1766700000}"
    }

    @Test fun normalizesPublicHttpsOriginsAndOnlyAllowsLoopbackHttpWhenOptedIn() {
        val strict = Blossom.UrlOptions()
        val loopback = Blossom.UrlOptions(allowLoopback = true)
        assertEquals("https://blossom.band", Blossom.normalizeServerURL("https://Blossom.Band/", strict))
        assertEquals("https://blossom.band", Blossom.normalizeServerURL("https://blossom.band:443", strict))
        assertNull(Blossom.normalizeServerURL("http://blossom.band", strict))
        assertNull(Blossom.normalizeServerURL("http://127.0.0.1:8080", strict))
        assertEquals("http://127.0.0.1:8080", Blossom.normalizeServerURL("http://127.0.0.1:8080", loopback))
        assertEquals("https://localhost:8443", Blossom.normalizeServerURL("https://localhost:8443", loopback))
        assertNull(Blossom.normalizeServerURL("https://user:pass@blossom.band", strict))
        assertNull(Blossom.normalizeServerURL("https://blossom.band/path", strict))
        assertNull(Blossom.normalizeServerURL("https://blossom.band?x=1", strict))
        assertNull(Blossom.normalizeServerURL("https://blossom.band#frag", strict))
        assertNull(Blossom.normalizeServerURL("https://192.168.1.2", strict))
        assertNull(Blossom.normalizeServerURL("https://10.0.0.1", strict))
        assertNull(Blossom.normalizeServerURL("https://169.254.169.254", strict))
        assertNull(Blossom.normalizeServerURL("ws://blossom.band", strict))
        assertNull(Blossom.normalizeServerURL("x".repeat(2049), strict))
    }

    @Test fun dedupesPreservesOrderAndCapsServerLists() {
        val values = ArrayList<String>()
        values.add("https://b.example")
        values.add("https://A.example/")
        values.add("https://b.example")
        for (i in 0 until 20) values.add("https://s$i.example")
        val list = Blossom.normalizeServerList(values)
        assertEquals("https://b.example", list[0])
        assertEquals("https://a.example", list[1])
        assertEquals(16, list.size)
    }

    @Test fun extractsLastHashOccurrenceWithOptionalExtension() {
        val hash = "0123456789abcdef".repeat(4)
        assertEquals(Blossom.HashLocation(hash, ".png"), Blossom.extractHash("https://cdn.example/$hash.png"))
        assertEquals(Blossom.HashLocation(hash, ""), Blossom.extractHash("https://cdn.example/nested/$hash?x=1#frag"))
        assertEquals(Blossom.HashLocation(hash, ".webp"), Blossom.extractHash("https://cdn.example/aaaa/${hash.uppercase()}.WEBP"))
        assertEquals(Blossom.HashLocation(hash, ""), Blossom.extractHash("https://cdn.example/$hash.png/extra"))
        assertNull(Blossom.extractHash("https://cdn.example/notahash.png"))
        assertNull(Blossom.extractHash("not a url"))
        assertNull(Blossom.extractHash("https://cdn.example/?hash=$hash"))
    }

    @Test fun validatesAllowedMediaUrls() {
        val hash = "ab".repeat(32)
        assertTrue(Blossom.isAllowedMediaURL("https://cdn.example/$hash.png"))
        assertFalse(Blossom.isAllowedMediaURL("http://cdn.example/$hash.png"))
        assertFalse(Blossom.isAllowedMediaURL("http://127.0.0.1:9000/$hash.png"))
        assertTrue(Blossom.isAllowedMediaURL("http://127.0.0.1:9000/$hash.png", Blossom.UrlOptions(allowLoopback = true)))
        assertFalse(Blossom.isAllowedMediaURL("https://user:pass@cdn.example/$hash.png"))
        assertFalse(Blossom.isAllowedMediaURL("https://localhost/$hash.png"))
    }

    @Test fun detectsMagicBytesAndValidatesDeclaredMime() {
        assertEquals("image/png", Blossom.detectImageMime(png))
        assertEquals("image/jpeg", Blossom.detectImageMime(jpeg))
        assertEquals("image/gif", Blossom.detectImageMime(gif))
        assertEquals("image/webp", Blossom.detectImageMime(webp))
        assertEquals("image/avif", Blossom.detectImageMime(avif))
        assertNull(Blossom.detectImageMime(svg))
        assertNull(Blossom.detectImageMime(byteArrayOf(1, 2, 3, 4)))
        assertEquals(listOf("image/png", "image/jpeg", "image/webp", "image/gif", "image/avif"), Blossom.ALLOWED_IMAGE_MIME_TYPES)

        assertEquals("image/png", Blossom.validateImageUpload(png, "image/png"))
        assertEquals("image/png", Blossom.validateImageUpload(png, "image/png; charset=binary"))
        fun codeOf(block: () -> Unit): String = try { block(); "" } catch (e: Blossom.BlossomError) { e.code }
        assertEquals("invalid-type", codeOf { Blossom.validateImageUpload(png, "image/jpeg") })
        assertEquals("invalid-type", codeOf { Blossom.validateImageUpload(svg, "image/svg+xml") })
        assertEquals("invalid-type", codeOf { Blossom.validateImageUpload(svg, "image/png") })
        assertEquals("empty", codeOf { Blossom.validateImageUpload(ByteArray(0), "image/png") })
        assertEquals("too-large", codeOf { Blossom.validateImageUpload(ByteArray(Blossom.MAX_BLOB_BYTES + 1), "image/png") })
    }

    @Test fun kind10063MatchesDeterministicVector() {
        val event = Blossom.makeSignedServerListEvent(
            listOf("https://blossom.band", "https://cdn.nostrcheck.me"),
            priv,
            pub,
            1766700100,
            Blossom.UrlOptions(allowLoopback = true),
        )
        assertEquals(Blossom.KIND_SERVER_LIST, event.kind)
        assertEquals(pub, event.pubkey)
        assertEquals(listOf(listOf("server", "https://blossom.band"), listOf("server", "https://cdn.nostrcheck.me")), event.tags)
        assertEquals("", event.content)
        assertEquals(listId, event.id)
        assertEquals(listSig, event.sig)
        assertTrue(event.verify())
        assertEquals(listOf("https://blossom.band", "https://cdn.nostrcheck.me"), Blossom.parseServerListEvent(event))
    }

    @Test fun parsesServerListPriorityDedupeAndRejectsTampered() {
        val event = Blossom.makeSignedServerListEvent(
            listOf("https://b.example", "https://a.example", "https://b.example"),
            priv,
            pub,
            100,
            Blossom.UrlOptions(allowLoopback = true),
        )
        assertEquals(listOf("https://b.example", "https://a.example"), Blossom.parseServerListEvent(event))
        assertNull(Blossom.parseServerListEvent(event.copy(content = "changed")))
        assertNull(Blossom.parseServerListEvent(event.copy(kind = 1)))
        fun codeOf(block: () -> Unit): String = try { block(); "" } catch (e: Blossom.BlossomError) { e.code }
        assertEquals("empty", codeOf { Blossom.makeSignedServerListEvent(emptyList(), priv, pub, 100) })
        assertEquals("empty", codeOf { Blossom.makeSignedServerListEvent(listOf("http://blossom.band"), priv, pub, 100) })
        assertEquals("invalid-server", codeOf { Blossom.makeSignedServerListEvent(listOf("https://blossom.band"), priv, pub, -1) })
    }

    @Test fun bud11AuthMatchesDeterministicVectorAndHeaderEncoding() {
        val options = Blossom.AuthOptions(
            sha256 = "ab".repeat(32),
            server = "https://blossom.band",
            action = "upload",
            nowSec = 1766700000,
            expirationSec = 300,
            allowLoopback = true,
        )
        val event = Blossom.makeBlossomAuthEvent(priv, options)
        assertEquals(Blossom.AUTH_KIND, event.kind)
        assertEquals(1766700000L, event.createdAt)
        assertEquals(
            listOf(
                listOf("t", "upload"),
                listOf("expiration", "1766700300"),
                listOf("x", "ab".repeat(32)),
                listOf("server", "blossom.band"),
            ),
            event.tags,
        )
        assertEquals("Upload " + "ab".repeat(32), event.content)
        assertEquals(authId, event.id)
        assertEquals(authSig, event.sig)
        assertTrue(event.verify())

        val header = Blossom.makeBlossomAuthHeader(priv, options)
        assertTrue(header.startsWith("Nostr "))
        val encoded = header.removePrefix("Nostr ")
        assertFalse(encoded.contains('+') || encoded.contains('/') || encoded.contains('='))
        val decoded = Base64.getUrlDecoder().decode(encoded).toString(Charsets.UTF_8)
        assertEquals(event.signedJson(), decoded)
        val parsed = NostrEvent.parse(decoded)
        assertEquals(event, parsed)
    }

    @Test fun authClampsExpirationSupportsActionOnlyAndRejectsInvalid() {
        val long = Blossom.makeBlossomAuthEvent(priv, Blossom.AuthOptions(nowSec = 1000, expirationSec = 999999))
        assertTrue(long.tags.contains(listOf("expiration", "4600")))
        val short = Blossom.makeBlossomAuthEvent(priv, Blossom.AuthOptions(nowSec = 1000, expirationSec = 0))
        assertTrue(short.tags.contains(listOf("expiration", "1001")))
        val plain = Blossom.makeBlossomAuthEvent(priv, Blossom.AuthOptions(nowSec = 10))
        assertEquals(listOf(listOf("t", "upload"), listOf("expiration", "310")), plain.tags)
        assertEquals("Upload", plain.content)
        fun codeOf(block: () -> Unit): String = try { block(); "" } catch (e: Blossom.BlossomError) { e.code }
        assertEquals("invalid-url", codeOf { Blossom.makeBlossomAuthEvent(priv, Blossom.AuthOptions(sha256 = "zz".repeat(32))) })
        assertEquals("invalid-server", codeOf { Blossom.makeBlossomAuthEvent(priv, Blossom.AuthOptions(server = "ftp://blossom.band")) })
    }

    @Test fun parsesValidBlobDescriptorsOnly() {
        val sha = "ab".repeat(32)
        val base = "{\"url\":\"https://blossom.band/$sha.png\",\"sha256\":\"$sha\",\"size\":12,\"type\":\"image/png\",\"uploaded\":100}"
        val parsed = Blossom.parseBlobDescriptor(base)
        assertEquals(Blossom.BlobDescriptor("https://blossom.band/$sha.png", sha, 12, "image/png", 100), parsed)
        assertNull(Blossom.parseBlobDescriptor(base.replace("image/png", "image/svg+xml")))
        assertNull(Blossom.parseBlobDescriptor(base.replace("https://blossom.band", "http://blossom.band")))
        assertNull(Blossom.parseBlobDescriptor(base.replace("https://blossom.band/$sha.png", "https://user@blossom.band/$sha.png")))
        assertNull(Blossom.parseBlobDescriptor(base.replace(sha, "not-hex")))
        assertNull(Blossom.parseBlobDescriptor(base.replace("\"size\":12", "\"size\":-1")))
        assertNull(Blossom.parseBlobDescriptor(base.replace("\"size\":12", "\"size\":${Blossom.MAX_BLOB_BYTES + 1}")))
        assertNull(Blossom.parseBlobDescriptor(base.replace("\"uploaded\":100", "\"uploaded\":-1")))
        assertNull(Blossom.parseBlobDescriptor(base.replace("https://blossom.band/$sha.png", "x".repeat(3000))))
        assertNull(Blossom.parseBlobDescriptor("null"))
        assertNull(Blossom.parseBlobDescriptor("[]"))
    }

    @Test fun uploadsWithBud13PutAndAuthHeader() = runBlocking {
        val server = "https://blossom.band"
        val sha = shaOf(png)
        val http = FakeBlossomHttp { req ->
            if (req.url == "$server/$sha") response(200, descriptorJson(server, png, "image/png"))
            else response(404, "no")
        }
        val descriptor = Blossom.uploadImageToServer(
            server, png, "image/png", priv,
            Blossom.RequestOptions(http = http, nowSec = 1766700000),
        )
        assertEquals(sha, descriptor.sha256)
        assertEquals(listOf("OPTIONS", "PUT"), http.calls.map { it.method })
        assertEquals(listOf("$server/$sha", "$server/$sha"), http.calls.map { it.url })
        assertTrue(http.calls[1].headers["Authorization"]!!.startsWith("Nostr "))
        assertEquals("image/png", http.calls[1].headers["Content-Type"])
    }

    @Test fun optionsCapabilityDiscoveryChoosesSupportedPath() = runBlocking {
        val server = "https://blossom.band"
        val sha = shaOf(png)
        val uploadOnly = FakeBlossomHttp { req ->
            when {
                req.method == "OPTIONS" && req.url == "$server/$sha" -> response(200, "", mapOf("Allow" to "GET, HEAD, OPTIONS"))
                req.method == "PUT" && req.url == "$server/upload" -> response(200, descriptorJson(server, png, "image/png"))
                else -> response(404, "no")
            }
        }
        Blossom.uploadImageToServer(
            server, png, "image/png", priv,
            Blossom.RequestOptions(http = uploadOnly, nowSec = 1766700000),
        )
        assertEquals(listOf("OPTIONS", "PUT"), uploadOnly.calls.map { it.method })
        assertEquals(listOf("$server/$sha", "$server/upload"), uploadOnly.calls.map { it.url })

        val mirror = "https://mirror.example"
        val source = "https://origin.example/$sha.png"
        val putOnlyMirror = FakeBlossomHttp { req ->
            when {
                req.method == "OPTIONS" && req.url == "$mirror/$sha" ->
                    response(204, "", mapOf("Access-Control-Allow-Methods" to "GET, HEAD, PUT, OPTIONS"))
                req.method == "GET" && req.url == source -> responseBytes(200, png, mapOf("content-type" to "image/png"))
                req.method == "PUT" && req.url == "$mirror/$sha" -> response(200, descriptorJson(mirror, png, "image/png"))
                else -> response(404, "no")
            }
        }
        Blossom.mirrorBlobToServer(mirror, sha, listOf(source), priv, Blossom.RequestOptions(http = putOnlyMirror, nowSec = 1766700000))
        assertEquals(listOf("OPTIONS", "GET", "PUT"), putOnlyMirror.calls.map { it.method })
        assertEquals(listOf("$mirror/$sha", source, "$mirror/$sha"), putOnlyMirror.calls.map { it.url })

        val flaky = FakeBlossomHttp { req ->
            when {
                req.method == "OPTIONS" -> throw IllegalStateException("offline")
                req.method == "PUT" && req.url == "$server/$sha" -> response(200, descriptorJson(server, png, "image/png"))
                else -> response(404, "no")
            }
        }
        Blossom.uploadImageToServer(
            server, png, "image/png", priv,
            Blossom.RequestOptions(http = flaky, nowSec = 1766700000),
        )
        assertEquals(listOf("OPTIONS", "PUT"), flaky.calls.map { it.method })
        assertEquals(listOf("$server/$sha", "$server/$sha"), flaky.calls.map { it.url })
    }

    @Test fun fallsBackToLegacyUploadAndDerivesDescriptorFromEmptyBody() = runBlocking {
        val server = "https://blossom.band"
        val sha = shaOf(png)
        val http = FakeBlossomHttp { req ->
            if (req.url == "$server/upload") response(200, "")
            else response(404, "not found")
        }
        val descriptor = Blossom.uploadImageToServer(
            server, png, "image/png", priv,
            Blossom.RequestOptions(http = http, nowSec = 1766700000),
        )
        assertEquals(listOf("OPTIONS", "PUT", "PUT"), http.calls.map { it.method })
        assertEquals(listOf("$server/$sha", "$server/$sha", "$server/upload"), http.calls.map { it.url })
        assertEquals(Blossom.BlobDescriptor("$server/$sha.png", sha, png.size.toLong(), "image/png", 1766700000), descriptor)
    }

    @Test fun mapsStatusFailuresReasonsAndHashMismatch() = runBlocking {
        val cases = listOf(401 to "unauthorized", 402 to "payment-required", 413 to "too-large", 415 to "unsupported", 429 to "rate-limited", 500 to "http")
        for ((status, code) in cases) {
            val http = FakeBlossomHttp { _ -> response(status, "body", mapOf("X-Reason" to "policy denied")) }
            var caught: Blossom.BlossomError? = null
            try {
                Blossom.uploadImageToServer("https://blossom.band", png, "image/png", priv, Blossom.RequestOptions(http = http))
            } catch (e: Blossom.BlossomError) {
                caught = e
            }
            assertNotNull(caught)
            assertEquals(code, caught!!.code)
            assertEquals(status, caught.status)
            assertTrue(caught.message.contains("policy denied"))
        }
        val http = FakeBlossomHttp { _ ->
            response(200, "{\"url\":\"https://blossom.band/${"cd".repeat(32)}.png\",\"sha256\":\"${"cd".repeat(32)}\",\"size\":${png.size},\"type\":\"image/png\",\"uploaded\":1}")
        }
        var caught: Blossom.BlossomError? = null
        try {
            Blossom.uploadImageToServer("https://blossom.band", png, "image/png", priv, Blossom.RequestOptions(http = http))
        } catch (e: Blossom.BlossomError) {
            caught = e
        }
        assertEquals("hash-mismatch", caught?.code)
    }

    @Test fun mirrorsViaBud13PostWithSourceReferences() = runBlocking {
        val server = "https://mirror.example"
        val sha = shaOf(png)
        val source = "https://origin.example/$sha.png"
        val http = FakeBlossomHttp { req ->
            if (req.url == "$server/$sha" && req.method == "POST") response(200, descriptorJson(server, png, "image/png"))
            else response(404, "no")
        }
        val descriptor = Blossom.mirrorBlobToServer(server, sha, listOf(source), priv, Blossom.RequestOptions(http = http, nowSec = 1766700000))
        assertEquals("$server/$sha.png", descriptor.url)
        assertEquals(listOf("OPTIONS", "POST"), http.calls.map { it.method })
        assertEquals("$server/$sha", http.calls[1].url)
        assertEquals(source, http.calls[1].body!!.toString(Charsets.UTF_8).trim())
    }

    @Test fun mirrorFallsBackToVerifiedFetchAndPut() = runBlocking {
        val server = "https://mirror.example"
        val sha = shaOf(png)
        val source = "https://origin.example/$sha.png"
        val http = FakeBlossomHttp { req ->
            when {
                req.url == "$server/$sha" && req.method == "POST" -> response(405, "unsupported")
                req.url == source && req.method == "GET" -> responseBytes(200, png, mapOf("content-type" to "image/png"))
                req.url == "$server/$sha" && req.method == "PUT" -> response(200, descriptorJson(server, png, "image/png"))
                else -> response(404, "no")
            }
        }
        val descriptor = Blossom.mirrorBlobToServer(server, sha, listOf(source), priv, Blossom.RequestOptions(http = http, nowSec = 1766700000))
        assertEquals(sha, descriptor.sha256)
        assertEquals(listOf("OPTIONS", "POST", "GET", "PUT"), http.calls.map { it.method })
    }

    @Test fun verifiesFetchedBytesMimeHashAndLimits() = runBlocking {
        val sha = shaOf(png)
        val url = "https://cdn.example/$sha.png"
        val ok = FakeBlossomHttp { _ -> responseBytes(200, png, mapOf("content-type" to "image/png", "content-length" to png.size.toString())) }
        val result = Blossom.fetchVerifiedBlob(url, sha, Blossom.RequestOptions(http = ok))
        assertEquals("image/png", result.mime)
        assertTrue(result.bytes.contentEquals(png))
        assertEquals("GET", ok.calls[0].method)
        assertEquals("image/png, image/jpeg, image/webp, image/gif, image/avif", ok.calls[0].headers["Accept"])

        suspend fun codeFor(block: suspend () -> Unit): String = try { block(); "" } catch (e: Blossom.BlossomError) { e.code }
        assertEquals("hash-mismatch", codeFor {
            Blossom.fetchVerifiedBlob(url, "cd".repeat(32), Blossom.RequestOptions(http = FakeBlossomHttp { _ -> responseBytes(200, png) }))
        })
        assertEquals("invalid-type", codeFor {
            Blossom.fetchVerifiedBlob(url, sha, Blossom.RequestOptions(http = FakeBlossomHttp { _ -> responseBytes(200, svg, mapOf("content-type" to "image/svg+xml")) }))
        })
        assertEquals("too-large", codeFor {
            Blossom.fetchVerifiedBlob(url, sha, Blossom.RequestOptions(http = FakeBlossomHttp { _ -> responseBytes(200, png, mapOf("content-length" to (Blossom.MAX_BLOB_BYTES + 1).toString())) }))
        })
        assertEquals("too-large", codeFor {
            Blossom.fetchVerifiedBlob(url, sha, Blossom.RequestOptions(http = FakeBlossomHttp { _ -> responseBytes(200, ByteArray(Blossom.MAX_BLOB_BYTES + 1)) }))
        })
        assertEquals("invalid-url", codeFor {
            Blossom.fetchVerifiedBlob("http://cdn.example/$sha.png", sha, Blossom.RequestOptions(http = FakeBlossomHttp { _ -> responseBytes(200, png) }))
        })
        val loop = Blossom.fetchVerifiedBlob("http://127.0.0.1:9000/$sha.png", sha, Blossom.RequestOptions(http = ok, allowLoopback = true))
        assertEquals("image/png", loop.mime)
        assertEquals("invalid-type", codeFor {
            Blossom.fetchVerifiedBlob(url, sha, Blossom.RequestOptions(http = FakeBlossomHttp { _ -> responseBytes(200, "<svg/>".toByteArray(), mapOf("content-type" to "text/plain")) }))
        })
        assertEquals("empty", codeFor {
            Blossom.fetchVerifiedBlob(url, sha, Blossom.RequestOptions(http = FakeBlossomHttp { _ -> responseBytes(200, ByteArray(0), mapOf("content-type" to "image/png")) }))
        })
    }

    @Test fun separatesHashAddressedImagesFromNonBlossomAndDedupesByHash() {
        val hashA = "aa".repeat(32)
        val hashB = "bb".repeat(32)
        val body = listOf(
            "![one](https://cdn.example/$hashA.png)",
            "![two](https://other.example/$hashA.webp)",
            "![three](https://tracker.example/pixel.png)",
            "![four](https://cdn.example/$hashB)",
            "![dup](https://cdn.example/$hashA.png)",
        ).joinToString("\n\n")
        val refs = Blossom.extractImageReferences(body, listOf("https://cover.example/$hashB.jpg"))
        assertEquals(listOf(hashA, hashB), refs.blossom.map { it.hash })
        assertEquals(listOf("https://cdn.example/$hashA.png", "https://other.example/$hashA.webp"), refs.blossom[0].sources)
        assertEquals(".png", refs.blossom[0].ext)
        assertEquals(listOf("https://cdn.example/$hashB", "https://cover.example/$hashB.jpg"), refs.blossom[1].sources)
        assertEquals(listOf("https://tracker.example/pixel.png"), refs.nonBlossom)
    }

    @Test fun recognizesConfiguredServersAndUploadsToFirstWorking() = runBlocking {
        assertFalse(Blossom.isConfigured(emptyList()))
        assertFalse(Blossom.isConfigured(listOf("http://127.0.0.1:9000")))
        assertTrue(Blossom.isConfigured(listOf("http://127.0.0.1:9000"), Blossom.UrlOptions(allowLoopback = true)))
        assertTrue(Blossom.isConfigured(listOf("https://blossom.band")))

        var caught: Blossom.BlossomError? = null
        try {
            Blossom.uploadToAnyServer(emptyList(), png, "image/png", priv)
        } catch (e: Blossom.BlossomError) {
            caught = e
        }
        assertEquals("not-configured", caught?.code)
        assertTrue(caught!!.message.contains("No Blossom media servers are configured"))

        val sha = shaOf(png)
        val http = FakeBlossomHttp { req ->
            if (req.method == "PUT" && req.url == "https://blossom.example/$sha") response(200, descriptorJson("https://blossom.example", png, "image/png"))
            else response(404, "no")
        }
        val uploaded = Blossom.uploadToAnyServer(
            listOf("https://blossom.example"), png, "image/png", priv,
            filename = "pic.png",
            options = Blossom.RequestOptions(http = http, nowSec = 1766700000),
        )
        assertEquals(sha, uploaded.sha256)
        assertEquals("https://blossom.example", uploaded.server)
        assertEquals("https://blossom.example/$sha.png", uploaded.url)
        assertEquals(png.size.toLong(), uploaded.size)
    }
}
