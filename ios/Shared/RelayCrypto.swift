import Foundation
import CryptoKit
import Security

/// Pushes through the VMflow Push Relay are encrypted by the VMflow server for
/// this phone alone, exactly like a web push (RFC 8291, aes128gcm). The relay
/// forwards ciphertext it cannot read. Shared by the app (key creation) and the
/// Notification Service Extension (decryption). Same scheme as the server's
/// `encryptPayload` (`_shared/web-push.ts`) and Android's `RelayCrypto.kt`;
/// test vectors in `HostTests/RelayCrypto`. Contract: docs/push-relay.md.
enum RelayCrypto {
    struct Keys: Codable, Equatable {
        /// Raw 32-byte P-256 private key, base64url. Never leaves the phone.
        var privateKey: String
        /// Uncompressed P-256 public key (65 bytes), base64url — `keys.p256dh`.
        var p256dh: String
        /// 16 random bytes, base64url — `keys.auth`.
        var auth: String
    }

    enum Failure: Error { case malformed, authentication, padding }

    static func generateKeys() -> Keys {
        let key = P256.KeyAgreement.PrivateKey()
        var auth = Data(count: 16)
        _ = auth.withUnsafeMutableBytes { SecRandomCopyBytes(kSecRandomDefault, 16, $0.baseAddress!) }
        return Keys(
            privateKey: b64(key.rawRepresentation),
            p256dh: b64(key.publicKey.x963Representation),
            auth: b64(auth)
        )
    }

    /// The plaintext of `ciphertext` (base64url aes128gcm body).
    static func decrypt(_ ciphertext: String, keys: Keys) throws -> Data {
        guard let body = unb64(ciphertext), body.count >= 21 + 65 + 17,
              let rawKey = unb64(keys.privateKey), let receiverPublic = unb64(keys.p256dh),
              let auth = unb64(keys.auth) else { throw Failure.malformed }
        let bytes = [UInt8](body)
        let salt = Data(bytes[0..<16])
        let idLen = Int(bytes[20])
        guard idLen == 65, bytes.count >= 21 + idLen + 17 else { throw Failure.malformed }
        let senderPublic = Data(bytes[21..<(21 + idLen)])
        let record = Data(bytes[(21 + idLen)...])

        let privateKey = try P256.KeyAgreement.PrivateKey(rawRepresentation: rawKey)
        let sender = try P256.KeyAgreement.PublicKey(x963Representation: senderPublic)
        let shared = try privateKey.sharedSecretFromKeyAgreement(with: sender).withUnsafeBytes { Data($0) }

        let ikm = hkdf(salt: auth, ikm: shared, info: Data("WebPush: info\0".utf8) + receiverPublic + senderPublic, length: 32)
        let cek = hkdf(salt: salt, ikm: ikm, info: Data("Content-Encoding: aes128gcm\0".utf8), length: 16)
        let nonce = hkdf(salt: salt, ikm: ikm, info: Data("Content-Encoding: nonce\0".utf8), length: 12)

        let padded: Data
        do {
            let box = try AES.GCM.SealedBox(
                nonce: AES.GCM.Nonce(data: nonce),
                ciphertext: record.dropLast(16),
                tag: record.suffix(16)
            )
            padded = try AES.GCM.open(box, using: SymmetricKey(data: cek))
        } catch {
            throw Failure.authentication
        }
        // One record: content, then the delimiter 0x02, then zero padding.
        var end = padded.count - 1
        let p = [UInt8](padded)
        while end >= 0 && p[end] == 0 { end -= 1 }
        guard end >= 0, p[end] == 2 else { throw Failure.padding }
        return Data(p[0..<end])
    }

    /// HKDF-SHA256 with a single output block (all lengths here are ≤ 32).
    static func hkdf(salt: Data, ikm: Data, info: Data, length: Int) -> Data {
        let prk = Data(HMAC<SHA256>.authenticationCode(for: ikm, using: SymmetricKey(data: salt)))
        let okm = Data(HMAC<SHA256>.authenticationCode(for: info + Data([1]), using: SymmetricKey(data: prk)))
        return okm.prefix(length)
    }

    static func b64(_ data: Data) -> String {
        data.base64EncodedString()
            .replacingOccurrences(of: "+", with: "-")
            .replacingOccurrences(of: "/", with: "_")
            .replacingOccurrences(of: "=", with: "")
    }

    static func unb64(_ text: String) -> Data? {
        var s = text.trimmingCharacters(in: .whitespaces)
            .replacingOccurrences(of: "-", with: "+")
            .replacingOccurrences(of: "_", with: "/")
            .replacingOccurrences(of: "=", with: "")
        while s.count % 4 != 0 { s += "=" }
        return Data(base64Encoded: s)
    }
}

/// The decrypted content of a relay push: the server's `PushPayload` as JSON
/// (`relayPlaintext` in `_shared/web-push.ts`).
struct RelayPayload {
    var title: String
    var subtitle: String?
    var body: String
    var image: String?
    /// iOS thread-id (one chat, one machine), as `aps.thread-id` would carry it.
    var group: String?
    /// The `data` block, as the userInfo of a direct APNs push would carry it.
    var data: [String: Any]

    init(json: Data) throws {
        guard let root = try JSONSerialization.jsonObject(with: json) as? [String: Any] else {
            throw RelayCrypto.Failure.malformed
        }
        title = root["title"] as? String ?? ""
        subtitle = (root["subtitle"] as? String).flatMap { $0.isEmpty ? nil : $0 }
        body = root["body"] as? String ?? ""
        image = root["image"] as? String
        group = root["group"] as? String
        var data = root["data"] as? [String: Any] ?? [:]
        if data["type"] == nil, let type = root["type"] as? String { data["type"] = type }
        self.data = data
    }
}
