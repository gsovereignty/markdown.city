package city.markdown.core

import kotlinx.serialization.json.Json as KJ
import kotlinx.serialization.json.JsonArray
import kotlinx.serialization.json.JsonObject
import kotlinx.serialization.json.JsonPrimitive
import kotlinx.serialization.json.intOrNull
import kotlinx.serialization.json.jsonObject
import kotlinx.serialization.json.longOrNull

data class NostrEvent(
    val kind: Int,
    val pubkey: String,
    val createdAt: Long,
    val tags: List<List<String>>,
    val content: String,
    val id: String? = null,
    val sig: String? = null,
) {
    /** NIP-01 canonical serialization for hashing: [0,pubkey,created_at,kind,tags,content]. */
    fun canonicalSerialization(): String =
        "[0,${Json.escape(pubkey)},$createdAt,$kind,${Json.tags(tags)},${Json.escape(content)}]"

    fun computeId(): String = Hex.encode(Crypto.sha256(canonicalSerialization().toByteArray(Charsets.UTF_8)))

    /** Compact JSON in field order kind, pubkey, created_at, tags, content, id, sig. */
    fun signedJson(): String {
        val sb = StringBuilder()
        sb.append("{\"kind\":").append(kind)
        sb.append(",\"pubkey\":").append(Json.escape(pubkey))
        sb.append(",\"created_at\":").append(createdAt)
        sb.append(",\"tags\":").append(Json.tags(tags))
        sb.append(",\"content\":").append(Json.escape(content))
        if (id != null) sb.append(",\"id\":").append(Json.escape(id))
        if (sig != null) sb.append(",\"sig\":").append(Json.escape(sig))
        sb.append('}')
        return sb.toString()
    }

    fun verify(): Boolean {
        val idHex = id ?: return false
        val sigHex = sig ?: return false
        val sigBytes = Hex.decode(sigHex) ?: return false
        val pubBytes = Hex.decode(pubkey) ?: return false
        val idBytes = Hex.decode(idHex) ?: return false
        if (sigBytes.size != 64 || pubBytes.size != 32 || idBytes.size != 32) return false
        if (computeId() != idHex) return false
        return Crypto.schnorrVerify(sigBytes, idBytes, pubBytes)
    }

    companion object {
        fun parse(json: String): NostrEvent? {
            val obj: JsonObject = try {
                KJ.parseToJsonElement(json).jsonObject
            } catch (e: Exception) {
                return null
            }
            val kind = (obj["kind"] as? JsonPrimitive)?.intOrNull ?: return null
            val pubkey = (obj["pubkey"] as? JsonPrimitive)?.takeIf { it.isString }?.content ?: return null
            val createdAt = (obj["created_at"] as? JsonPrimitive)?.longOrNull ?: return null
            val rawTags = obj["tags"] as? JsonArray ?: return null
            val content = (obj["content"] as? JsonPrimitive)?.takeIf { it.isString }?.content ?: return null
            val tags = ArrayList<List<String>>()
            for (rt in rawTags) {
                val arr = rt as? JsonArray ?: return null
                val row = ArrayList<String>()
                for (x in arr) {
                    val s = (x as? JsonPrimitive)?.takeIf { it.isString }?.content ?: return null
                    row.add(s)
                }
                tags.add(row)
            }
            val id = (obj["id"] as? JsonPrimitive)?.takeIf { it.isString }?.content
            val sig = (obj["sig"] as? JsonPrimitive)?.takeIf { it.isString }?.content
            return NostrEvent(kind, pubkey, createdAt, tags, content, id, sig)
        }
    }
}
