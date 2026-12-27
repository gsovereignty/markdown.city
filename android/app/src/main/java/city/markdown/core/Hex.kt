package city.markdown.core

import java.security.SecureRandom

object Hex {
    private val TABLE = "0123456789abcdef".toCharArray()
    private val rng = SecureRandom()

    fun encode(bytes: ByteArray): String {
        val out = CharArray(bytes.size * 2)
        for (i in bytes.indices) {
            val v = bytes[i].toInt() and 0xff
            out[i * 2] = TABLE[v ushr 4]
            out[i * 2 + 1] = TABLE[v and 0x0f]
        }
        return String(out)
    }

    fun decode(hex: String): ByteArray? {
        if (hex.length % 2 != 0) return null
        val out = ByteArray(hex.length / 2)
        var i = 0
        while (i < hex.length) {
            val hi = nibble(hex[i])
            val lo = nibble(hex[i + 1])
            if (hi < 0 || lo < 0) return null
            out[i / 2] = ((hi shl 4) or lo).toByte()
            i += 2
        }
        return out
    }

    private fun nibble(c: Char): Int = when (c) {
        in '0'..'9' -> c - '0'
        in 'a'..'f' -> c - 'a' + 10
        in 'A'..'F' -> c - 'A' + 10
        else -> -1
    }

    fun randomBytes(count: Int): ByteArray = ByteArray(count).also { rng.nextBytes(it) }
}
