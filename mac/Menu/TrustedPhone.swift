import Foundation
import Security

// One approval per Mac account. The invitation, voice state, and screen
// permission never enter the Keychain. Preserve the approved capability scope.
struct TrustedPhone: Codable, Equatable {
    let key: String
    let skydive: Bool
    let tailnet: Bool

    var valid: Bool {
        key.utf8.count == 64 && key.utf8.allSatisfy { (48...57).contains($0) || (97...102).contains($0) }
    }
}

struct PhoneKeychain {
    let service: String

    private var query: [String: Any] {
        [kSecClass as String: kSecClassGenericPassword,
         kSecAttrService as String: service,
         kSecAttrAccount as String: "approved-phone",
         kSecAttrSynchronizable as String: false]
    }

    enum Failure: Error { case unavailable }

    func read() throws -> TrustedPhone? {
        var request = query
        request[kSecReturnData as String] = true
        var item: CFTypeRef?
        let status = SecItemCopyMatching(request as CFDictionary, &item)
        if status == errSecItemNotFound { return nil }
        guard status == errSecSuccess, let data = item as? Data,
              let phone = try? JSONDecoder().decode(TrustedPhone.self, from: data),
              phone.valid else { throw Failure.unavailable }
        return phone
    }

    // Never replace another approval implicitly. Remove it locally first.
    func add(_ phone: TrustedPhone) throws {
        guard phone.valid else { throw Failure.unavailable }
        var item = query
        item[kSecValueData as String] = try JSONEncoder().encode(phone)
        item[kSecAttrAccessible as String] = kSecAttrAccessibleWhenUnlockedThisDeviceOnly
        item[kSecAttrLabel as String] = "Scubadive trusted phone"
        guard SecItemAdd(item as CFDictionary, nil) == errSecSuccess else { throw Failure.unavailable }
    }

    func remove() throws {
        let status = SecItemDelete(query as CFDictionary)
        guard status == errSecSuccess || status == errSecItemNotFound else { throw Failure.unavailable }
    }
}
