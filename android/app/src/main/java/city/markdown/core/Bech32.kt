package city.markdown.core

object Bech32 {
    private const val CHARSET = "qpzry9x8gf2tvdw0s3jn54khce6mua7l"
    private val GEN = intArrayOf(0x3b6a57b2, 0x26508e6d, 0x1ea119fa, 0x3d4233dd, 0x2a1462b3)

    private fun polymod(values: IntArray): Int {
        var chk = 1
        for (v in values) {
            val top = chk ushr 25
            chk = ((chk and 0x1ffffff) shl 5) xor v
            for (i in 0 until 5) {
                if (((top ushr i) and 1) != 0) chk = chk xor GEN[i]
            }
        }
        return chk
    }

    private fun hrpExpand(hrp: String): IntArray {
        val chars = hrp.toByteArray(Charsets.UTF_8)
        val out = IntArray(chars.size * 2 + 1)
        for (i in chars.indices) {
            out[i] = (chars[i].toInt() and 0xff) ushr 5
            out[chars.size + 1 + i] = (chars[i].toInt() and 0xff) and 31
        }
        out[chars.size] = 0
        return out
    }

    private fun convertBits(data: ByteArray, from: Int, to: Int, pad: Boolean): ByteArray? {
        var acc = 0
        var bits = 0
        val ret = ArrayList<Byte>()
        val maxv = (1 shl to) - 1
        for (b in data) {
            val v = b.toInt() and 0xff
            if ((v ushr from) != 0) return null
            acc = (acc shl from) or v
            bits += from
            while (bits >= to) {
                bits -= to
                ret.add(((acc ushr bits) and maxv).toByte())
            }
        }
        if (pad) {
            if (bits > 0) ret.add(((acc shl (to - bits)) and maxv).toByte())
        } else if (bits >= from || ((acc shl (to - bits)) and maxv) != 0) {
            return null
        }
        return ret.toByteArray()
    }

    fun encode(hrp: String, data: ByteArray): String {
        val five = convertBits(data, 8, 5, true)!!
        val expanded = hrpExpand(hrp)
        val values = IntArray(expanded.size + five.size + 6)
        expanded.copyInto(values, 0)
        for (i in five.indices) values[expanded.size + i] = five[i].toInt() and 0xff
        val mod = polymod(values) xor 1
        val sb = StringBuilder(hrp).append('1')
        for (b in five) sb.append(CHARSET[b.toInt() and 0xff])
        for (i in 0 until 6) sb.append(CHARSET[(mod ushr (5 * (5 - i))) and 31])
        return sb.toString()
    }

    fun decode(bech: String): Pair<String, ByteArray>? {
        val lower = bech.lowercase()
        if (lower != bech && bech.uppercase() != bech) return null
        val pos = lower.lastIndexOf('1')
        if (pos < 1) return null
        val hrp = lower.substring(0, pos)
        val dataPart = lower.substring(pos + 1)
        if (dataPart.length < 6) return null
        val values = IntArray(dataPart.length)
        for (i in dataPart.indices) {
            val idx = CHARSET.indexOf(dataPart[i])
            if (idx < 0) return null
            values[i] = idx
        }
        val expanded = hrpExpand(hrp)
        val check = IntArray(expanded.size + values.size)
        expanded.copyInto(check, 0)
        values.copyInto(check, expanded.size)
        if (polymod(check) != 1) return null
        val payload = ByteArray(values.size - 6) { values[it].toByte() }
        val bytes = convertBits(payload, 5, 8, false) ?: return null
        return Pair(hrp, bytes)
    }
}
