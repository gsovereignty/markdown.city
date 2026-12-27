package city.markdown.core

/** RFC 8439 ChaCha20 stream cipher: 32-byte key, 12-byte nonce, initial block counter 0. */
object ChaCha20 {
    private fun rotl(v: Int, n: Int): Int = (v shl n) or (v ushr (32 - n))

    private fun quarter(s: IntArray, a: Int, b: Int, c: Int, d: Int) {
        s[a] += s[b]; s[d] = rotl(s[d] xor s[a], 16)
        s[c] += s[d]; s[b] = rotl(s[b] xor s[c], 12)
        s[a] += s[b]; s[d] = rotl(s[d] xor s[a], 8)
        s[c] += s[d]; s[b] = rotl(s[b] xor s[c], 7)
    }

    private fun le32(b: ByteArray, o: Int): Int =
        (b[o].toInt() and 0xff) or
            ((b[o + 1].toInt() and 0xff) shl 8) or
            ((b[o + 2].toInt() and 0xff) shl 16) or
            ((b[o + 3].toInt() and 0xff) shl 24)

    fun xor(key: ByteArray, nonce: ByteArray, data: ByteArray): ByteArray {
        require(key.size == 32) { "key must be 32 bytes" }
        require(nonce.size == 12) { "nonce must be 12 bytes" }
        val state = intArrayOf(
            0x61707865, 0x3320646e, 0x79622d32, 0x6b206574,
            le32(key, 0), le32(key, 4), le32(key, 8), le32(key, 12),
            le32(key, 16), le32(key, 20), le32(key, 24), le32(key, 28),
            0, le32(nonce, 0), le32(nonce, 4), le32(nonce, 8),
        )
        val working = IntArray(16)
        val ks = ByteArray(64)
        val out = ByteArray(data.size)
        var counter = 0
        var offset = 0
        while (offset < data.size) {
            state[12] = counter
            state.copyInto(working)
            repeat(10) {
                quarter(working, 0, 4, 8, 12)
                quarter(working, 1, 5, 9, 13)
                quarter(working, 2, 6, 10, 14)
                quarter(working, 3, 7, 11, 15)
                quarter(working, 0, 5, 10, 15)
                quarter(working, 1, 6, 11, 12)
                quarter(working, 2, 7, 8, 13)
                quarter(working, 3, 4, 9, 14)
            }
            for (i in 0 until 16) {
                val v = working[i] + state[i]
                ks[i * 4] = (v and 0xff).toByte()
                ks[i * 4 + 1] = ((v ushr 8) and 0xff).toByte()
                ks[i * 4 + 2] = ((v ushr 16) and 0xff).toByte()
                ks[i * 4 + 3] = ((v ushr 24) and 0xff).toByte()
            }
            val n = minOf(64, data.size - offset)
            for (i in 0 until n) {
                out[offset + i] = (data[offset + i].toInt() xor (ks[i].toInt() and 0xff)).toByte()
            }
            offset += n
            counter += 1
        }
        return out
    }
}
