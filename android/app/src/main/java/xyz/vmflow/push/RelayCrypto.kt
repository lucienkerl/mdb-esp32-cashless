package xyz.vmflow.push

import java.math.BigInteger
import java.security.KeyFactory
import java.security.KeyPairGenerator
import java.security.PrivateKey
import java.security.SecureRandom
import java.security.interfaces.ECPrivateKey
import java.security.interfaces.ECPublicKey
import java.security.spec.ECGenParameterSpec
import java.security.spec.ECParameterSpec
import java.security.spec.ECPoint
import java.security.spec.ECPublicKeySpec
import java.security.spec.PKCS8EncodedKeySpec
import java.util.Base64
import javax.crypto.Cipher
import javax.crypto.KeyAgreement
import javax.crypto.Mac
import javax.crypto.spec.GCMParameterSpec
import javax.crypto.spec.SecretKeySpec

/**
 * Pushes through the VMflow Push Relay are encrypted by the VMflow server for
 * this phone alone, exactly like a web push (RFC 8291, aes128gcm). The relay
 * forwards ciphertext it cannot read. Pure JVM, unit-tested against the
 * RFC's own example (RelayCryptoTest). Contract: docs/push-relay.md.
 */
object RelayCrypto {
    /** A key pair for one server binding: what the phone keeps and what the server gets. */
    @kotlinx.serialization.Serializable
    data class Keys(
        /** PKCS#8 private key, base64url. Never leaves the phone. */
        val privateKey: String,
        /** Uncompressed P-256 public key (65 bytes), base64url — `keys.p256dh`. */
        val p256dh: String,
        /** 16 random bytes, base64url — `keys.auth`. */
        val auth: String,
    )

    class DecryptionException(message: String) : Exception(message)

    fun generateKeys(random: SecureRandom = SecureRandom()): Keys {
        val generator = KeyPairGenerator.getInstance("EC")
        generator.initialize(ECGenParameterSpec("secp256r1"), random)
        val pair = generator.generateKeyPair()
        val auth = ByteArray(16).also(random::nextBytes)
        return Keys(
            privateKey = b64(pair.private.encoded),
            p256dh = b64(uncompressed(pair.public as ECPublicKey)),
            auth = b64(auth),
        )
    }

    /** The plaintext of [ciphertext] (base64url aes128gcm body). */
    fun decrypt(ciphertext: String, keys: Keys): String {
        val body = unb64(ciphertext)
        if (body.size < 21 + 65 + 17) throw DecryptionException("too short")
        val salt = body.copyOfRange(0, 16)
        val idLen = body[20].toInt() and 0xff
        if (idLen != 65 || body.size < 21 + idLen + 17) throw DecryptionException("bad header")
        val senderPublic = body.copyOfRange(21, 21 + idLen)
        val record = body.copyOfRange(21 + idLen, body.size)

        val privateKey = KeyFactory.getInstance("EC").generatePrivate(PKCS8EncodedKeySpec(unb64(keys.privateKey)))
        val receiverPublic = unb64(keys.p256dh)
        val shared = ecdh(privateKey, senderPublic)

        val ikm = hkdf(unb64(keys.auth), shared, "WebPush: info\u0000".toByteArray() + receiverPublic + senderPublic, 32)
        val cek = hkdf(salt, ikm, "Content-Encoding: aes128gcm\u0000".toByteArray(), 16)
        val nonce = hkdf(salt, ikm, "Content-Encoding: nonce\u0000".toByteArray(), 12)

        val padded = try {
            Cipher.getInstance("AES/GCM/NoPadding").run {
                init(Cipher.DECRYPT_MODE, SecretKeySpec(cek, "AES"), GCMParameterSpec(128, nonce))
                doFinal(record)
            }
        } catch (e: Exception) {
            throw DecryptionException("authentication failed")
        }
        // One record: content, then the delimiter 0x02, then zero padding.
        var end = padded.size - 1
        while (end >= 0 && padded[end] == 0.toByte()) end--
        if (end < 0 || padded[end] != 2.toByte()) throw DecryptionException("bad padding")
        return String(padded, 0, end, Charsets.UTF_8)
    }

    private fun ecdh(privateKey: PrivateKey, peerUncompressed: ByteArray): ByteArray {
        val params: ECParameterSpec = (privateKey as ECPrivateKey).params
        if (peerUncompressed[0] != 4.toByte()) throw DecryptionException("bad sender key")
        val x = BigInteger(1, peerUncompressed.copyOfRange(1, 33))
        val y = BigInteger(1, peerUncompressed.copyOfRange(33, 65))
        val peer = KeyFactory.getInstance("EC").generatePublic(ECPublicKeySpec(ECPoint(x, y), params))
        return KeyAgreement.getInstance("ECDH").run {
            init(privateKey)
            doPhase(peer, true)
            generateSecret()
        }
    }

    /** HKDF-SHA256 with a single output block (all lengths here are ≤ 32). */
    internal fun hkdf(salt: ByteArray, ikm: ByteArray, info: ByteArray, length: Int): ByteArray {
        val prk = hmac(salt, ikm)
        return hmac(prk, info + byteArrayOf(1)).copyOf(length)
    }

    private fun hmac(key: ByteArray, data: ByteArray): ByteArray =
        Mac.getInstance("HmacSHA256").run {
            init(SecretKeySpec(key, "HmacSHA256"))
            doFinal(data)
        }

    internal fun uncompressed(key: ECPublicKey): ByteArray {
        fun fixed(n: BigInteger): ByteArray {
            val raw = n.toByteArray()
            return when {
                raw.size == 32 -> raw
                raw.size > 32 -> raw.copyOfRange(raw.size - 32, raw.size)
                else -> ByteArray(32 - raw.size) + raw
            }
        }
        return byteArrayOf(4) + fixed(key.w.affineX) + fixed(key.w.affineY)
    }

    /** PKCS#8 for a raw 32-byte P-256 private key, for tests with fixed keys. */
    internal fun privateKeyFromRaw(raw: ByteArray): String {
        val params = (
            KeyPairGenerator.getInstance("EC").apply { initialize(ECGenParameterSpec("secp256r1")) }
                .generateKeyPair().private as ECPrivateKey
            ).params
        val key = KeyFactory.getInstance("EC").generatePrivate(
            java.security.spec.ECPrivateKeySpec(BigInteger(1, raw), params),
        )
        return b64(key.encoded)
    }

    fun b64(bytes: ByteArray): String = Base64.getUrlEncoder().withoutPadding().encodeToString(bytes)

    fun unb64(text: String): ByteArray = try {
        Base64.getUrlDecoder().decode(text.trim().trimEnd('='))
    } catch (e: IllegalArgumentException) {
        throw DecryptionException("not base64url")
    }
}
