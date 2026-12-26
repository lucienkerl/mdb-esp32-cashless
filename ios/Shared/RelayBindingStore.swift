import Foundation
import Security

/// This phone's binding at the VMflow Push Relay: which relay device id the
/// signed-in server knows, and the keys its pushes are encrypted with. Kept in
/// the keychain group shared with the Notification Service Extension (first
/// entry of `keychain-access-groups` in both entitlements), readable after the
/// first unlock so pushes on a locked phone can be decrypted.
struct RelayBinding: Codable, Equatable {
    /// "<server url>|<user id>": whose binding this is.
    var owner: String
    var relayURL: String
    var serverId: String
    var deviceId: String
    var deviceSecret: String
    var token: String
    var keys: RelayCrypto.Keys
}

enum RelayBindingStore {
    private static let service = "vmflow.push-relay"
    private static let account = "binding"
    private static var accessGroup: String? {
        Bundle.main.object(forInfoDictionaryKey: "VMFRelayKeychainGroup") as? String
    }

    private static func base() -> [String: Any] {
        var query: [String: Any] = [
            kSecClass as String: kSecClassGenericPassword,
            kSecAttrService as String: service,
            kSecAttrAccount as String: account,
        ]
        if let group = accessGroup, !group.hasPrefix("$(") { query[kSecAttrAccessGroup as String] = group }
        return query
    }

    static func load() -> RelayBinding? {
        var query = base()
        query[kSecReturnData as String] = true
        query[kSecMatchLimit as String] = kSecMatchLimitOne
        var item: CFTypeRef?
        guard SecItemCopyMatching(query as CFDictionary, &item) == errSecSuccess,
              let data = item as? Data else { return nil }
        return try? JSONDecoder().decode(RelayBinding.self, from: data)
    }

    static func save(_ binding: RelayBinding) {
        guard let data = try? JSONEncoder().encode(binding) else { return }
        delete()
        var item = base()
        item[kSecAttrAccessible as String] = kSecAttrAccessibleAfterFirstUnlockThisDeviceOnly
        item[kSecValueData as String] = data
        SecItemAdd(item as CFDictionary, nil)
    }

    static func delete() {
        SecItemDelete(base() as CFDictionary)
    }
}

/// The app's calls to the VMflow Push Relay (docs/push-relay.md, contract in
/// the relay repo's docs/api.md). Same flow as Android's `RelayPush.kt`.
enum RelayClient {
    enum Failure: Error { case status(Int) }

    /// "sandbox" for Debug builds (development APNs), "production" otherwise.
    static var apnsEnvironment: String {
        #if DEBUG
        return "sandbox"
        #else
        return "production"
        #endif
    }

    /// Makes sure the relay knows this APNs token for `serverId` and returns
    /// the binding. Reuses the stored one when it is for the same owner,
    /// server and token; a new token is sent with PUT; anything else signs
    /// the old binding off first.
    static func ensureBinding(owner: String, relayURL: String, serverId: String, token: String) async throws -> RelayBinding {
        if let old = RelayBindingStore.load() {
            if old.owner == owner, old.relayURL == relayURL, old.serverId == serverId {
                if old.token == token { return old }
                let (status, _) = try await request(
                    "PUT", "\(relayURL)/v1/devices/\(old.deviceId)",
                    body: ["device_secret": old.deviceSecret, "token": token, "apns_env": apnsEnvironment]
                )
                if (200..<300).contains(status) {
                    var updated = old
                    updated.token = token
                    RelayBindingStore.save(updated)
                    return updated
                }
            }
            await forget()
        }
        let (status, data) = try await request("POST", "\(relayURL)/v1/devices", body: [
            "server_id": serverId,
            "platform": "ios",
            "token": token,
            "bundle_id": Bundle.main.bundleIdentifier ?? "",
            "apns_env": apnsEnvironment,
        ])
        guard status == 200 || status == 201 else { throw Failure.status(status) }
        struct Registered: Decodable { let device_id: String; let device_secret: String }
        let registered = try JSONDecoder().decode(Registered.self, from: data)
        let binding = RelayBinding(
            owner: owner, relayURL: relayURL, serverId: serverId,
            deviceId: registered.device_id, deviceSecret: registered.device_secret,
            token: token, keys: RelayCrypto.generateKeys()
        )
        RelayBindingStore.save(binding)
        return binding
    }

    /// Tells the relay which binding of this token is still wanted; every
    /// other one (an earlier server, an earlier account) is deleted there, so
    /// the phone never keeps getting pushes from a server it left.
    static func sync(relayURL: String, token: String, keep: RelayBinding?) async throws {
        let keepList: [[String: String]] = keep.map { [["device_id": $0.deviceId, "device_secret": $0.deviceSecret]] } ?? []
        _ = try await request("POST", "\(relayURL)/v1/devices/sync", body: [
            "platform": "ios", "token": token, "keep": keepList,
        ])
    }

    /// Signs this phone off at the relay (best effort) and forgets the binding.
    static func forget() async {
        guard let binding = RelayBindingStore.load() else { return }
        RelayBindingStore.delete()
        _ = try? await request("DELETE", "\(binding.relayURL)/v1/devices/\(binding.deviceId)", secret: binding.deviceSecret)
    }

    private static func request(_ method: String, _ url: String, body: [String: Any]? = nil, secret: String? = nil) async throws -> (Int, Data) {
        guard let target = URL(string: url) else { throw Failure.status(0) }
        var request = URLRequest(url: target, timeoutInterval: 15)
        request.httpMethod = method
        request.setValue("application/json", forHTTPHeaderField: "Content-Type")
        if let secret { request.setValue(secret, forHTTPHeaderField: "X-Device-Secret") }
        if let body { request.httpBody = try JSONSerialization.data(withJSONObject: body) }
        let (data, response) = try await URLSession.shared.data(for: request)
        return ((response as? HTTPURLResponse)?.statusCode ?? 0, data)
    }
}
