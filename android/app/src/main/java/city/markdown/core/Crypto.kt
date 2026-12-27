package city.markdown.core

import fr.acinq.secp256k1.Secp256k1
import java.io.ByteArrayOutputStream
import java.security.MessageDigest
import javax.crypto.Mac
import javax.crypto.spec.SecretKeySpec

object Crypto {
    private val secp: Secp256k1 = Secp256k1.get()

    fun sha256(data: ByteArray): ByteArray = MessageDigest.getInstance("SHA-256").digest(data)

    fun hmacSha256(key: ByteArray, data: ByteArray): ByteArray {
        val mac = Mac.getInstance("HmacSHA256")
        mac.init(SecretKeySpec(key, "HmacSHA256"))
        return mac.doFinal(data)
    }

    fun hmacSha256(key: ByteArray, parts: List<ByteArray>): ByteArray {
        val mac = Mac.getInstance("HmacSHA256")
        mac.init(SecretKeySpec(key, "HmacSHA256"))
        for (p in parts) mac.update(p)
        return mac.doFinal()
    }

    fun hkdfExtract(salt: ByteArray, ikm: ByteArray): ByteArray = hmacSha256(salt, ikm)

    fun hkdfExpand(prk: ByteArray, info: ByteArray, length: Int): ByteArray {
        val out = ByteArrayOutputStream()
        var t = ByteArray(0)
        var counter = 1
        while (out.size() < length) {
            val mac = Mac.getInstance("HmacSHA256")
            mac.init(SecretKeySpec(prk, "HmacSHA256"))
            mac.update(t)
            mac.update(info)
            mac.update(counter.toByte())
            t = mac.doFinal()
            out.write(t)
            counter += 1
        }
        return out.toByteArray().copyOf(length)
    }

    fun isValidPrivateKey(priv: ByteArray): Boolean = try {
        priv.size == 32 && secp.secKeyVerify(priv)
    } catch (e: Exception) {
        false
    }

    /** 32-byte x-only public key. */
    fun pubkeyXOnly(priv: ByteArray): ByteArray {
        val uncompressed = secp.pubkeyCreate(priv)
        require(uncompressed.size == 65) { "unexpected pubkey size ${uncompressed.size}" }
        return uncompressed.copyOfRange(1, 33)
    }

    fun schnorrSign(message32: ByteArray, priv: ByteArray, aux: ByteArray = ByteArray(32)): ByteArray {
        val msg = if (message32.size == 32) message32 else sha256(message32)
        return secp.signSchnorr(msg, priv, aux)
    }

    fun schnorrVerify(signature: ByteArray, message32: ByteArray, pubkeyXOnly: ByteArray): Boolean {
        if (signature.size != 64 || message32.size != 32 || pubkeyXOnly.size != 32) return false
        return try {
            secp.verifySchnorr(signature, message32, pubkeyXOnly)
        } catch (e: Exception) {
            false
        }
    }

    /** ECDH x-coordinate of priv * lift_x(pubXOnly) (32 bytes). */
    fun ecdhX(priv: ByteArray, pubXOnly: ByteArray): ByteArray {
        require(priv.size == 32 && pubXOnly.size == 32)
        val compressed = ByteArray(33)
        compressed[0] = 0x02
        pubXOnly.copyInto(compressed, 1)
        return secp.ecdhRaw(priv, compressed)
    }
}
