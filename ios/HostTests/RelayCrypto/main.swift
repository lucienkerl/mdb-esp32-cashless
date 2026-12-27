import Foundation

// RelayCrypto — the cases of Android's RelayCryptoTest.kt. Run via ./run.sh.

var failures = 0
var checks = 0

func expect<T: Equatable>(_ actual: T, _ expected: T, _ label: String, line: Int = #line) {
    checks += 1
    if actual != expected {
        failures += 1
        print("FAIL [\(label)] line \(line):\n  got      \(String(describing: actual))\n  expected \(String(describing: expected))")
    }
}

// RFC 8291, Appendix A.
let rfcKeys = RelayCrypto.Keys(
    privateKey: "q1dXpw3UpT5VOmu_cf_v6ih07Aems3njxI-JWgLcM94",
    p256dh: "BCVxsr7N_eNgVRqvHtD0zTZsEc6-VV-JvLexhqUzORcxaOzi6-AYWXvTBHm4bjyPjs7Vd8pZGH6SRpkNtoIAiw4",
    auth: "BTBZMqHH6r4Tts7J_aSIgg"
)
let rfcBody = "DGv6ra1nlYgDCS1FRnbzlwAAEABBBP4z9KsN6nGRTbVYI_c7VJSPQTBtkgcy27mlmlMoZIIgDll6e3vCYLocInmYWAmS6TlzAC8wEqKK6PBru3jl7A_yl95bQpu6cVPTpK4Mqgkf1CXztLVBSt2Ks3oZwbuwXPXLWyouBWLVWGNWQexSgSxsj_Qulcy4a-fN"
expect(
    (try? RelayCrypto.decrypt(rfcBody, keys: rfcKeys)).map { String(decoding: $0, as: UTF8.self) },
    "When I grow up, I want to be a watermelon",
    "RFC 8291 example"
)

// Encrypted by the server's own code (encryptPayload(relayPlaintext(…))).
let serverKeys = RelayCrypto.Keys(
    privateKey: "nOkWa68VALgmYGqoTzqFEn7CTnAiUYFHM9cHdTWcll0",
    p256dh: "BBhZgQ8W0alM798NnSiPWYsxhOF_KZz4RntZt-5CjeBuwRcjnqguYD9hSlRGXA3oO0kRteLYtdCsF1ZHpmErkY0",
    auth: "3SajR7YkWOF9sQVLJ54l9g"
)
let serverBody = "DRSh8S7k31cVUnLj-gKxpAAAEABBBHnN83RLkhPhHxEO6KFYWDmsvSlkq0v-0Nd11g8sPd2j5G_ctMx4YEg1uDeK3Ku8cGAdTfVIq33k4X_HieBDbD803YD0T-BMKa-7kgkPa-qKga_2u5aaMiDYIi6KYM_4wbmXpvgvUZ9lYQg2c9beXtNq-wYJgwsR8o8exLWoRwxSV8prLAEbpMD-ku2yxvzWYEpF7bhWy5BrDdvV9nzs-AWohdygjQ4-W75WuwBvsRxm1O341Pjt"
if let plain = try? RelayCrypto.decrypt(serverBody, keys: serverKeys), let push = try? RelayPayload(json: plain) {
    expect(push.title, "Verkauf 🎉", "server push title")
    expect(push.body, "Cola 1,50 €", "server push body")
    expect(push.data["type"] as? String, "sale", "server push type")
    expect(push.data["machine_id"] as? String, "x", "server push data")
} else {
    failures += 1
    print("FAIL [server push] could not decrypt")
}

// Fresh keys have the sizes the server checks.
let fresh = RelayCrypto.generateKeys()
expect(RelayCrypto.unb64(fresh.p256dh)?.count, 65, "p256dh size")
expect(RelayCrypto.unb64(fresh.auth)?.count, 16, "auth size")
expect(RelayCrypto.unb64(fresh.privateKey)?.count, 32, "private key size")

// A push for other keys is refused, never shown garbled.
expect((try? RelayCrypto.decrypt(serverBody, keys: fresh)) == nil, true, "other keys refused")

if failures > 0 {
    print("\(failures) of \(checks) checks failed")
    exit(1)
}
print("RelayCrypto: all \(checks) checks passed")
