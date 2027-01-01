package city.markdown.core

/** NIP-19 bech32 entity decoding used for NIP-27 reference tags in public documents. */
object Nip19 {
    const val MAX_LENGTH = 5000

    sealed class Pointer {
        data class Npub(val pubkeyHex: String) : Pointer()
        data class Note(val idHex: String) : Pointer()
        data class Nprofile(val pubkeyHex: String, val relays: List<String>) : Pointer()
        data class Nevent(val idHex: String, val authorHex: String?, val kind: Long?, val relays: List<String>) : Pointer()
        data class Naddr(val identifier: String, val pubkeyHex: String, val kind: Long, val relays: List<String>) : Pointer()
    }

    private data class TlvRecord(val type: Int, val value: ByteArray)

    private fun parseTlv(bytes: ByteArray): List<TlvRecord>? {
        val records = ArrayList<TlvRecord>()
        var offset = 0
        while (offset < bytes.size) {
            if (offset + 2 > bytes.size) return null
            val type = bytes[offset].toInt() and 0xff
            val length = bytes[offset + 1].toInt() and 0xff
            offset += 2
            if (offset + length > bytes.size) return null
            records.add(TlvRecord(type, bytes.copyOfRange(offset, offset + length)))
            offset += length
        }
        return records
    }

    private fun printableAscii(bytes: ByteArray): String? {
        for (b in bytes) {
            val v = b.toInt() and 0xff
            if (v < 0x21 || v > 0x7e) return null
        }
        return String(bytes, Charsets.UTF_8)
    }

    private fun uint32(bytes: ByteArray): Long =
        ((bytes[0].toLong() and 0xff) shl 24) or ((bytes[1].toLong() and 0xff) shl 16) or
            ((bytes[2].toLong() and 0xff) shl 8) or (bytes[3].toLong() and 0xff)

    private class ParsedTlv(
        val special: ByteArray?,
        val author: ByteArray?,
        val kind: Long?,
        val relays: List<String>,
        val invalid: Boolean,
    )

    private fun parseRecords(bytes: ByteArray): ParsedTlv? {
        val records = parseTlv(bytes) ?: return null
        var special: ByteArray? = null
        var author: ByteArray? = null
        var kind: Long? = null
        val relays = ArrayList<String>()
        var badAuthor = false
        var badKind = false
        for (record in records) {
            when (record.type) {
                0 -> if (special == null) special = record.value
                1 -> {
                    val relay = if (record.value.isNotEmpty() && record.value.size <= 512) printableAscii(record.value) else null
                    if (relay != null) relays.add(relay)
                }
                2 -> {
                    if (record.value.size != 32) badAuthor = true else if (author == null) author = record.value
                }
                3 -> {
                    if (record.value.size != 4) badKind = true else if (kind == null) kind = uint32(record.value)
                }
                // Unknown TLV types are ignored, per NIP-19.
            }
        }
        return ParsedTlv(special, author, kind, relays, badAuthor || badKind)
    }

    fun decode(code: String): Pointer? {
        val trimmed = code.trim()
        if (trimmed.isEmpty() || trimmed.length > MAX_LENGTH) return null
        val decoded = Bech32.decode(trimmed) ?: return null
        val hrp = decoded.first
        val payload = decoded.second
        return when (hrp) {
            "npub" -> if (payload.size == 32) Pointer.Npub(Hex.encode(payload)) else null
            "note" -> if (payload.size == 32) Pointer.Note(Hex.encode(payload)) else null
            "nprofile" -> {
                val tlv = parseRecords(payload) ?: return null
                if (tlv.invalid) return null
                val special = tlv.special ?: return null
                if (special.size != 32) return null
                Pointer.Nprofile(Hex.encode(special), tlv.relays)
            }
            "nevent" -> {
                val tlv = parseRecords(payload) ?: return null
                if (tlv.invalid) return null
                val special = tlv.special ?: return null
                if (special.size != 32) return null
                Pointer.Nevent(
                    idHex = Hex.encode(special),
                    authorHex = tlv.author?.let { Hex.encode(it) },
                    kind = tlv.kind,
                    relays = tlv.relays,
                )
            }
            "naddr" -> {
                val tlv = parseRecords(payload) ?: return null
                if (tlv.invalid) return null
                val special = tlv.special ?: return null
                val author = tlv.author ?: return null
                val kind = tlv.kind ?: return null
                Pointer.Naddr(
                    identifier = String(special, Charsets.UTF_8),
                    pubkeyHex = Hex.encode(author),
                    kind = kind,
                    relays = tlv.relays,
                )
            }
            else -> null
        }
    }
}
