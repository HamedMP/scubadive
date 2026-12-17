import Foundation

@main struct TrustedPhoneSmoke {
    static func main() throws {
        let store = PhoneKeychain(service: "dev.scubadive.menu.test." + UUID().uuidString)
        let empty = try store.read()
        precondition(empty == nil)
        let invalid = TrustedPhone(key: "expired", skydive: false, tailnet: false)
        do { try store.add(invalid); fatalError("invalid phone accepted") }
        catch PhoneKeychain.Failure.unavailable {}
        let sample = TrustedPhone(key: String(repeating: "ab", count: 32), skydive: true, tailnet: false)
        try store.add(sample)
        defer { try? store.remove() }
        let saved = try store.read()
        precondition(saved == sample)
        do { try store.add(sample); fatalError("duplicate accepted") }
        catch PhoneKeychain.Failure.unavailable {}
        try store.remove()
        let removed = try store.read()
        precondition(removed == nil)
        print("Isolated Keychain save, load, duplicate protection and deletion passed.")
    }
}
