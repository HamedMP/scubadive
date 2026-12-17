import Foundation
import Security

// Store only the approved credential. Invitations, six digits, media and
// microphone state are never persisted or synced to another device.
struct PairingStore: Codable {
    let key: String
    let origin: String?
    let screen: Bool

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
        var item = Self.query
        item[kSecValueData as String] = data
        item[kSecAttrAccessible as String] = kSecAttrAccessibleWhenUnlockedThisDeviceOnly
        Self.forget()
        return SecItemAdd(item as CFDictionary, nil) == errSecSuccess
    }

    static func forget() {
        SecItemDelete(query as CFDictionary)
    }
}
