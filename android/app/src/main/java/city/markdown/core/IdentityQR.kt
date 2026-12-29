package city.markdown.core

import java.io.ByteArrayOutputStream
import java.util.Locale

/** Parsed contents of a pairing QR code: identity key plus optional relay hints. */
data class IdentityQRContent(
    val nsec: String,
    val privKey: ByteArray,
    val relays: List<RelayEntry>,
) {
    override fun equals(other: Any?): Boolean {
        if (this === other) return true
        if (other !is IdentityQRContent) return false
        return nsec == other.nsec && privKey.contentEquals(other.privKey) && relays == other.relays
    }

    override fun hashCode(): Int {
        var result = nsec.hashCode()
        result = 31 * result + privKey.contentHashCode()
        result = 31 * result + relays.hashCode()
        return result
    }
}

/**
 * Versioned pairing QR payload carried between Markdown City devices.
 * Format: markdowncity://pair/v1?nsec=<percent-encoded nsec>&relay=<percent-encoded entry spec>[&relay=...]
 * The parser also accepts raw nsec/hex keys, nostr:nsec1... and other URIs containing nsec=.
 */
object IdentityQR {
    const val maxRelaysInQR = 10

    /** True when the input looks like a pairing URI/query payload rather than a raw nsec/hex key. */
    fun looksLikePairingPayload(raw: String): Boolean {
        val lower = raw.trim().lowercase(Locale.ROOT)
        return lower.startsWith("markdowncity:") || lower.startsWith("nostr:") || lower.contains("nsec=")
    }

    private val NSEC_TOKEN = Regex("nsec1[02-9ac-hj-np-z]+", RegexOption.IGNORE_CASE)

    private fun isUnreserved(b: Int): Boolean =
        (b in 65..90) || (b in 97..122) || (b in 48..57) || b == 45 || b == 46 || b == 95 || b == 126

    private fun percentEncode(s: String): String {
        val sb = StringBuilder()
        for (byte in s.toByteArray(Charsets.UTF_8)) {
            val b = byte.toInt() and 0xff
            if (isUnreserved(b)) {
                sb.append(b.toChar())
            } else {
                sb.append(String.format("%%%02X", b))
            }
        }
        return sb.toString()
    }

    private fun hexValue(c: Byte): Int? = when (c.toInt() and 0xff) {
        in 48..57 -> (c.toInt() and 0xff) - 48
        in 65..70 -> (c.toInt() and 0xff) - 55
        in 97..102 -> (c.toInt() and 0xff) - 87
        else -> null
    }

    private fun percentDecode(s: String): String {
        val bytes = s.toByteArray(Charsets.UTF_8)
        val out = ByteArrayOutputStream(bytes.size)
        var i = 0
        while (i < bytes.size) {
            val b = bytes[i]
            if (b == 37.toByte() && i + 2 < bytes.size) {
                val hi = hexValue(bytes[i + 1])
                val lo = hexValue(bytes[i + 2])
                if (hi != null && lo != null) {
                    out.write((hi shl 4) or lo)
                    i += 3
                    continue
                }
            }
            if (b == 43.toByte()) {
                out.write(32) // '+' as space for query-style payloads
            } else {
                out.write(b.toInt())
            }
            i += 1
        }
        return String(out.toByteArray(), Charsets.UTF_8)
    }

    fun encode(entries: List<RelayEntry>, nsec: String): String {
        val parts = ArrayList<String>()
        parts.add("nsec=" + percentEncode(nsec))
        for (entry in entries.take(maxRelaysInQR)) {
            parts.add("relay=" + percentEncode(entry.spec))
        }
        return "markdowncity://pair/v1?" + parts.joinToString("&")
    }

    fun parse(raw: String): IdentityQRContent {
        val trimmed = raw.trim()
        val lower = trimmed.lowercase(Locale.ROOT)
        var candidate: String? = null
        val relaySpecs = ArrayList<String>()
        var query: String? = null
        if (lower.startsWith("markdowncity:") || lower.startsWith("nostr:")) {
            val qIndex = trimmed.indexOf('?')
            if (qIndex >= 0) {
                query = trimmed.substring(qIndex + 1)
            } else if (lower.startsWith("nostr:")) {
                candidate = trimmed.substring("nostr:".length)
            }
        } else if (lower.contains("nsec=")) {
            // Bare query-style payloads such as "nsec=...&relay=..." are accepted too.
            query = trimmed
        }
        if (query != null) {
            for (part in query.split('&')) {
                if (part.isEmpty()) continue
                val eq = part.indexOf('=')
                if (eq < 0) continue
                val key = part.substring(0, eq).lowercase(Locale.ROOT)
                val value = percentDecode(part.substring(eq + 1))
                if (key == "nsec") {
                    candidate = value
                } else if (key == "relay") {
                    relaySpecs.add(value)
                }
            }
        }

        var key: ByteArray? = null
        if (candidate != null) {
            key = SyncEngine.parseIdentity(candidate)
        } else {
            val direct = try { SyncEngine.parseIdentity(trimmed) } catch (e: Exception) { null }
            if (direct != null) {
                key = direct
            } else {
                val match = NSEC_TOKEN.find(trimmed)
                if (match != null) {
                    key = try { SyncEngine.parseIdentity(match.value) } catch (e: Exception) { null }
                }
            }
        }
        val priv = key
        if (priv == null || !Crypto.isValidPrivateKey(priv)) {
            throw IllegalArgumentException("QR code does not contain a valid nsec identity key")
        }
        val nsec = Bech32.encode("nsec", priv)
        val entries = ArrayList<RelayEntry>()
        val index = HashMap<String, Int>()
        for (spec in relaySpecs) {
            val entry = try { RelayDirectory.parseEntrySpec(spec) } catch (e: Exception) { null } ?: continue
            val k = RelayDirectory.normalizeRelayURL(entry.url)
            val i = index[k]
            if (i != null) {
                entries[i] = entries[i].copy(read = entries[i].read || entry.read, write = entries[i].write || entry.write)
            } else {
                index[k] = entries.size
                entries.add(entry)
            }
        }
        val finalEntries = if (entries.isNotEmpty() && entries.none { it.write }) emptyList() else entries
        return IdentityQRContent(nsec = nsec, privKey = priv, relays = finalEntries)
    }
}
