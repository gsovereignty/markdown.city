package city.markdown.core

import java.security.MessageDigest
import java.util.Base64

class Nip44Exception(message: String) : Exception(message)

object Nip44 {
    const val VERSION: Byte = 2

    data class MessageKeys(val chachaKey: ByteArray, val chachaNonce: ByteArray, val hmacKey: ByteArray) {
        override fun equals(other: Any?): Boolean = other is MessageKeys && chachaKey.contentEquals(other.chachaKey) && chachaNonce.contentEquals(other.chachaNonce) && hmacKey.contentEquals(other.hmacKey)
        override fun hashCode(): Int = 31 * (31 * chachaKey.contentHashCode() + chachaNonce.contentHashCode()) + hmacKey.contentHashCode()
    }

    fun conversationKey(privA: ByteArray, pubB: ByteArray): ByteArray {
        val sharedX = Crypto.ecdhX(privA, pubB)
        return Crypto.hkdfExtract("nip44-v2".toByteArray(Charsets.UTF_8), sharedX)
    }

    fun messageKeys(conversationKey: ByteArray, nonce: ByteArray): MessageKeys {
        if (conversationKey.size != 32 || nonce.size != 32) throw Nip44Exception("invalid key or nonce")
        val keys = Crypto.hkdfExpand(conversationKey, nonce, 76)
        return MessageKeys(keys.copyOfRange(0, 32), keys.copyOfRange(32, 44), keys.copyOfRange(44, 76))
    }

    fun calcPaddedLen(len: Int): Int {
        require(len >= 1) { "expected positive integer" }
        if (len <= 32) return 32
        var nextPower = 1
        while (nextPower < len) nextPower = nextPower shl 1
        val chunk = if (nextPower <= 256) 32 else nextPower / 8
        return chunk * ((len - 1) / chunk + 1)
    }

    fun pad(plaintext: ByteArray): ByteArray {
        val len = plaintext.size
        require(len >= 1) { "plaintext must not be empty" }
        val prefix: ByteArray = if (len >= 65536) {
            byteArrayOf(0, 0, ((len ushr 24) and 0xff).toByte(), ((len ushr 16) and 0xff).toByte(), ((len ushr 8) and 0xff).toByte(), (len and 0xff).toByte())
        } else {
            byteArrayOf(((len ushr 8) and 0xff).toByte(), (len and 0xff).toByte())
        }
        val paddedLen = calcPaddedLen(len)
        val out = ByteArray(prefix.size + paddedLen)
        prefix.copyInto(out, 0)
        plaintext.copyInto(out, prefix.size)
        return out
    }

    fun unpad(padded: ByteArray): ByteArray {
        if (padded.size < 2) throw Nip44Exception("invalid padding")
        val firstTwo = ((padded[0].toInt() and 0xff) shl 8) or (padded[1].toInt() and 0xff)
        val unpaddedLen: Int
        val prefixLen: Int
        if (firstTwo == 0) {
            if (padded.size < 6) throw Nip44Exception("invalid padding")
            val len = ((padded[2].toLong() and 0xff) shl 24) or ((padded[3].toLong() and 0xff) shl 16) or ((padded[4].toLong() and 0xff) shl 8) or (padded[5].toLong() and 0xff)
            if (len < 65536 || len > Int.MAX_VALUE) throw Nip44Exception("invalid padding")
            unpaddedLen = len.toInt()
            prefixLen = 6
        } else {
            unpaddedLen = firstTwo
            prefixLen = 2
        }
        if (unpaddedLen < 1) throw Nip44Exception("invalid padding")
        if (padded.size != prefixLen + calcPaddedLen(unpaddedLen)) throw Nip44Exception("invalid padding")
        return padded.copyOfRange(prefixLen, prefixLen + unpaddedLen)
    }

    fun encrypt(plaintext: String, conversationKey: ByteArray, nonce: ByteArray): String {
        val padded = pad(plaintext.toByteArray(Charsets.UTF_8))
        val keys = messageKeys(conversationKey, nonce)
        val ciphertext = ChaCha20.xor(keys.chachaKey, keys.chachaNonce, padded)
        val mac = Crypto.hmacSha256(keys.hmacKey, listOf(nonce, ciphertext))
        val payload = ByteArray(1 + 32 + ciphertext.size + 32)
        payload[0] = VERSION
        nonce.copyInto(payload, 1)
        ciphertext.copyInto(payload, 33)
        mac.copyInto(payload, 33 + ciphertext.size)
        return Base64.getEncoder().encodeToString(payload)
    }

    fun decrypt(payload: String, conversationKey: ByteArray): String {
        if (payload.length < 132) throw Nip44Exception("invalid payload length")
        val data = try {
            Base64.getDecoder().decode(payload)
        } catch (e: IllegalArgumentException) {
            throw Nip44Exception("invalid base64")
        }
        if (data.size < 99) throw Nip44Exception("invalid data length")
        if (data[0] != VERSION) throw Nip44Exception("unknown encryption version")
        val nonce = data.copyOfRange(1, 33)
        val ciphertext = data.copyOfRange(33, data.size - 32)
        val mac = data.copyOfRange(data.size - 32, data.size)
        val keys = messageKeys(conversationKey, nonce)
        val expected = Crypto.hmacSha256(keys.hmacKey, listOf(nonce, ciphertext))
        if (!MessageDigest.isEqual(expected, mac)) throw Nip44Exception("invalid MAC")
        val padded = ChaCha20.xor(keys.chachaKey, keys.chachaNonce, ciphertext)
        return String(unpad(padded), Charsets.UTF_8)
    }
}
