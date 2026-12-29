package city.markdown.core

import kotlinx.serialization.json.Json as KJ
import kotlinx.serialization.json.JsonArray
import kotlinx.serialization.json.JsonObject
import kotlinx.serialization.json.JsonPrimitive
import kotlinx.serialization.json.jsonObject
import kotlinx.serialization.json.longOrNull

class SidecarException(message: String) : Exception(message)

/**
 * mc2 sidecar object (docs/MC2_SIDECAR_SPEC.md §3): encrypted summary + keywords for one exact
 * content revision of a note. Advisory derived data; never part of note conflict resolution.
 */
data class Sidecar(
    val v: Int = 2,
    val op: String = "meta",
    val id: String,
    val contentHash: String,
    val summary: String,
    val keywords: List<String>,
    val model: String,
    val generatedAt: Long,
    val device: String,
    val opId: String,
) {
    /** Canonical compact JSON, fixed field order (§3). */
    fun toJsonString(): String {
        return "{\"v\":${v},\"op\":\"meta\",\"id\":${Json.escape(id)},\"content_hash\":${Json.escape(contentHash)},\"summary\":${Json.escape(summary)},\"keywords\":${Json.stringArray(keywords)},\"model\":${Json.escape(model)},\"generated_at\":${generatedAt},\"device\":${Json.escape(device)},\"op_id\":${Json.escape(opId)}}"
    }

    companion object {
        private val CONTENT_HASH = Regex("^[0-9a-f]{64}$")
        private val EXPECTED_FIELDS = setOf(
            "v", "op", "id", "content_hash", "summary", "keywords",
            "model", "generated_at", "device", "op_id",
        )

        /** SHA-256 hex of the compact JSON array [title, body, tags] of the winning mc1 put op. */
        fun contentHash(title: String, body: String, tags: List<String>): String {
            val json = "[" + Json.escape(title) + "," + Json.escape(body) + "," + Json.stringArray(tags) + "]"
            return Hex.encode(Crypto.sha256(json.toByteArray(Charsets.UTF_8)))
        }

        fun contentHash(note: Note): String = contentHash(note.title, note.body, note.tags)

        /** Total order key (generated_at, device, op_id); greater wins. Byte-wise UTF-8 ties. */
        fun compare(a: Sidecar, b: Sidecar): Int {
            if (a.generatedAt != b.generatedAt) return if (a.generatedAt < b.generatedAt) -1 else 1
            val d = Operation.compareBytes(a.device.toByteArray(Charsets.UTF_8), b.device.toByteArray(Charsets.UTF_8))
            if (d != 0) return d
            return Operation.compareBytes(a.opId.toByteArray(Charsets.UTF_8), b.opId.toByteArray(Charsets.UTF_8))
        }

        fun isGreater(a: Sidecar, b: Sidecar): Boolean = compare(a, b) > 0

        fun parse(json: String): Sidecar {
            val obj: JsonObject = try {
                KJ.parseToJsonElement(json).jsonObject
            } catch (e: Exception) {
                throw SidecarException("not a JSON object")
            }
            if (obj.keys != EXPECTED_FIELDS) throw SidecarException("fields")
            fun str(k: String): String = (obj[k] as? JsonPrimitive)?.takeIf { it.isString }?.content
                ?: throw SidecarException("bad $k")
            fun num(k: String): Long {
                val p = obj[k] as? JsonPrimitive ?: throw SidecarException("bad $k")
                if (p.isString) throw SidecarException("bad $k")
                return p.longOrNull ?: throw SidecarException("bad $k")
            }
            val v = num("v")
            if (v != 2L) throw SidecarException("bad v")
            val op = str("op")
            if (op != "meta") throw SidecarException("bad op")
            val id = str("id")
            if (!Operation.isValidNoteId(id)) throw SidecarException("bad id")
            val contentHash = str("content_hash")
            if (!isValidContentHash(contentHash)) throw SidecarException("bad content_hash")
            val summary = str("summary")
            if (!isValidSummary(summary)) throw SidecarException("bad summary")
            val rawKeywords = obj["keywords"] as? JsonArray ?: throw SidecarException("bad keywords")
            val keywords = ArrayList<String>(rawKeywords.size)
            for (item in rawKeywords) {
                val k = (item as? JsonPrimitive)?.takeIf { it.isString }?.content
                    ?: throw SidecarException("bad keyword")
                if (!isValidKeyword(k)) throw SidecarException("bad keyword")
                keywords.add(k)
            }
            if (keywords.size > 12) throw SidecarException("too many keywords")
            if (keywords.toSet().size != keywords.size) throw SidecarException("duplicate keywords")
            val model = str("model")
            if (!isValidModel(model)) throw SidecarException("bad model")
            val generatedAt = num("generated_at")
            if (generatedAt <= 0) throw SidecarException("bad generated_at")
            val device = str("device")
            if (device.isEmpty() || device.length > 64) throw SidecarException("bad device")
            val opId = str("op_id")
            if (!Operation.isValidOpId(opId)) throw SidecarException("bad op_id")
            return Sidecar(
                v = 2,
                op = "meta",
                id = id,
                contentHash = contentHash,
                summary = summary,
                keywords = keywords,
                model = model,
                generatedAt = generatedAt,
                device = device,
                opId = opId,
            )
        }

        fun isValidContentHash(s: String): Boolean = CONTENT_HASH.matches(s)

        private fun isWhitespace(ch: Char): Boolean =
            Character.isWhitespace(ch) || Character.isSpaceChar(ch) || ch == '\u0085'

        private fun trimWs(s: String): String = s.trim { isWhitespace(it) }

        private fun hasControl(s: String, allowNewlineTab: Boolean): Boolean {
            for (ch in s) {
                val v = ch.code
                if (v == 0x7F) return true
                if (v <= 0x1F) {
                    if (allowNewlineTab && (v == 0x0A || v == 0x09)) continue
                    return true
                }
            }
            return false
        }

        fun isValidSummary(s: String): Boolean {
            val bytes = s.toByteArray(Charsets.UTF_8).size
            return bytes in 1..1024 && !hasControl(s, allowNewlineTab = true)
        }

        fun isValidKeyword(s: String): Boolean {
            val bytes = s.toByteArray(Charsets.UTF_8).size
            if (bytes !in 1..48) return false
            if (trimWs(s) != s) return false
            return !hasControl(s, allowNewlineTab = false)
        }

        fun isValidModel(s: String): Boolean {
            val bytes = s.toByteArray(Charsets.UTF_8).size
            return bytes in 1..128 && !hasControl(s, allowNewlineTab = false)
        }

        // Generator normalization (§3.3: generators MUST normalize)

        private fun truncateUtf8(s: String, maxBytes: Int): String {
            val sb = StringBuilder()
            var i = 0
            var count = 0
            while (i < s.length) {
                val cp = s.codePointAt(i)
                val chunk = String(Character.toChars(cp))
                val n = chunk.toByteArray(Charsets.UTF_8).size
                if (count + n > maxBytes) break
                sb.appendCodePoint(cp)
                count += n
                i += Character.charCount(cp)
            }
            return sb.toString()
        }

        private fun stripControls(s: String, keepNewlineTab: Boolean): String {
            val sb = StringBuilder(s.length)
            for (ch in s) {
                val v = ch.code
                if (v == 0x7F) continue
                if (v <= 0x1F) {
                    if (keepNewlineTab && (v == 0x0A || v == 0x09)) {
                        sb.append(ch)
                    } else if (ch == '\r') {
                        if (keepNewlineTab) sb.append('\n')
                    }
                    continue
                }
                sb.append(ch)
            }
            return sb.toString()
        }

        fun normalizeSummary(raw: String): String {
            val cleaned = trimWs(stripControls(raw, keepNewlineTab = true))
            val truncated = truncateUtf8(cleaned, 1024)
            if (!isValidSummary(truncated)) throw SidecarException("summary is empty")
            return truncated
        }

        fun normalizeKeywords(raw: List<String>): List<String> {
            val out = ArrayList<String>()
            val seen = HashSet<String>()
            for (item in raw) {
                var k = trimWs(stripControls(item, keepNewlineTab = false))
                if (k.isEmpty()) continue
                k = trimWs(truncateUtf8(k, 48))
                if (k.isEmpty()) continue
                if (!seen.add(k)) continue
                out.add(k)
                if (out.size == 12) break
            }
            return out
        }

        fun normalizeModel(raw: String): String {
            val cleaned = trimWs(stripControls(raw, keepNewlineTab = false))
            val model = truncateUtf8(cleaned, 128)
            if (!isValidModel(model)) throw SidecarException("model is empty")
            return model
        }
    }
}
