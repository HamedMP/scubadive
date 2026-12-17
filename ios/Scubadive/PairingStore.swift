import Foundation
import Security

// Store one approval and its reconnect preference. Invitations, digits, media and
// microphone state are never persisted or synced to another device.
struct PairingStore: Codable {
    let key: String
    let origin: String?
    // Absent in older records, which reconnected automatically. Never restore
    // screen availability from disk. Wait for a fresh announcement instead.
    var disconnected: Bool? = nil

    private static var query: [String: Any] {
        [kSecClass as String: kSecClassGenericPassword,
         kSecAttrService as String: "dev.scubadive.ios.pair",
         kSecAttrAccount as String: "laptop"]
    }

    static func read() -> PairingStore? {
        var request = query
        request[kSecReturnData as String] = true
        var item: CFTypeRef?
        guard SecItemCopyMatching(request as CFDictionary, &item) == errSecSuccess,
              let data = item as? Data,
              let saved = try? JSONDecoder().decode(Self.self, from: data),
              Invitation.hex(saved.key, count: 64) else { return nil }
        return saved
    }

    func save() -> Bool {
        guard let data = try? JSONEncoder().encode(self) else { return false }
        let fields: [String: Any] = [
            kSecValueData as String: data,
            kSecAttrAccessible as String: kSecAttrAccessibleWhenUnlockedThisDeviceOnly
        ]
        let status = SecItemUpdate(Self.query as CFDictionary, fields as CFDictionary)
        if status != errSecItemNotFound { return status == errSecSuccess }
        let item = Self.query.merging(fields) { _, value in value }
        return SecItemAdd(item as CFDictionary, nil) == errSecSuccess
    }

    static func forget() {
        SecItemDelete(query as CFDictionary)
    }
}
