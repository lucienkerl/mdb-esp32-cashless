package xyz.vmflow.push

import org.junit.Assert.assertEquals
import org.junit.Assert.assertThrows
import org.junit.Test

/** Same scheme as the server's `encryptPayload` (`_shared/web-push.ts`) and the iOS extension. */
class RelayCryptoTest {
    /** RFC 8291, Appendix A. */
    @Test
    fun `decrypts the RFC example`() {
        val keys = RelayCrypto.Keys(
            privateKey = RelayCrypto.privateKeyFromRaw(RelayCrypto.unb64("q1dXpw3UpT5VOmu_cf_v6ih07Aems3njxI-JWgLcM94")),
            p256dh = "BCVxsr7N_eNgVRqvHtD0zTZsEc6-VV-JvLexhqUzORcxaOzi6-AYWXvTBHm4bjyPjs7Vd8pZGH6SRpkNtoIAiw4",
            auth = "BTBZMqHH6r4Tts7J_aSIgg",
        )
        val body = "DGv6ra1nlYgDCS1FRnbzlwAAEABBBP4z9KsN6nGRTbVYI_c7VJSPQTBtkgcy27mlmlMoZIIgDll6e3vCYLocInmYWAmS6TlzAC8wEqKK6PBru3jl7A_yl95bQpu6cVPTpK4Mqgkf1CXztLVBSt2Ks3oZwbuwXPXLWyouBWLVWGNWQexSgSxsj_Qulcy4a-fN"
        assertEquals("When I grow up, I want to be a watermelon", RelayCrypto.decrypt(body, keys))
    }

    /** Encrypted by the server's own code (`encryptPayload(relayPlaintext(…))`). */
    @Test
    fun `decrypts what the VMflow server sends`() {
        val keys = RelayCrypto.Keys(
            privateKey = RelayCrypto.privateKeyFromRaw(RelayCrypto.unb64("nOkWa68VALgmYGqoTzqFEn7CTnAiUYFHM9cHdTWcll0")),
            p256dh = "BBhZgQ8W0alM798NnSiPWYsxhOF_KZz4RntZt-5CjeBuwRcjnqguYD9hSlRGXA3oO0kRteLYtdCsF1ZHpmErkY0",
            auth = "3SajR7YkWOF9sQVLJ54l9g",
        )
        val body = "DRSh8S7k31cVUnLj-gKxpAAAEABBBHnN83RLkhPhHxEO6KFYWDmsvSlkq0v-0Nd11g8sPd2j5G_ctMx4YEg1uDeK3Ku8cGAdTfVIq33k4X_HieBDbD803YD0T-BMKa-7kgkPa-qKga_2u5aaMiDYIi6KYM_4wbmXpvgvUZ9lYQg2c9beXtNq-wYJgwsR8o8exLWoRwxSV8prLAEbpMD-ku2yxvzWYEpF7bhWy5BrDdvV9nzs-AWohdygjQ4-W75WuwBvsRxm1O341Pjt"
        val push = RelayPayload.parse(RelayCrypto.decrypt(body, keys))
        assertEquals("Verkauf 🎉", push.title)
        assertEquals("Cola 1,50 €", push.body)
        assertEquals("sale", push.data["type"])
        assertEquals("x", push.data["machine_id"])
    }

    @Test
    fun `fresh keys have the sizes the server expects`() {
        val keys = RelayCrypto.generateKeys()
        assertEquals(65, RelayCrypto.unb64(keys.p256dh).size)
        assertEquals(16, RelayCrypto.unb64(keys.auth).size)
    }

    @Test
    fun `a push for other keys is refused, not shown garbled`() {
        val other = RelayCrypto.generateKeys()
        assertThrows(RelayCrypto.DecryptionException::class.java) {
            RelayCrypto.decrypt("DRSh8S7k31cVUnLj-gKxpAAAEABBBHnN83RLkhPhHxEO6KFYWDmsvSlkq0v-0Nd11g8sPd2j5G_ctMx4YEg1uDeK3Ku8cGAdTfVIq33k4X_HieBDbD803YD0T-BMKa-7kgkPa-qKga_2u5aaMiDYIi6KYM_4wbmXpvgvUZ9lYQg2c9beXtNq-wYJgwsR8o8exLWoRwxSV8prLAEbpMD-ku2yxvzWYEpF7bhWy5BrDdvV9nzs-AWohdygjQ4-W75WuwBvsRxm1O341Pjt", other)
        }
    }
}
