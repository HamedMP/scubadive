import Combine
import Foundation

protocol LiveKeyStore {
    static var presence: LiveKeychain.Presence { get }
    static func save(_ value: String) throws
    static func load() throws -> String
    static func forget() throws
}

extension LiveKeychain: LiveKeyStore {}

@MainActor final class LiveAccess: ObservableObject {
    private let store: LiveKeyStore.Type
    private let onForget: () -> Void
    @Published private(set) var presence: LiveKeychain.Presence

    init(store: LiveKeyStore.Type = LiveKeychain.self, onForget: @escaping () -> Void = {}) {
        self.store = store
        self.onForget = onForget
        presence = store.presence
    }

    @Published private(set) var keyStatus = ""
    var ready: Bool { presence == .saved }

    func refresh() {
        presence = store.presence
        keyStatus = ""
    }

    func save(_ input: String) {
        guard presence == .missing else { return }
        let value = input.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !value.isEmpty, value.utf8.count <= 1024, value.utf8.allSatisfy({ (33...126).contains($0) }) else {
            keyStatus = "Check your OpenAI API key."
            return
        }
        do {
            try store.save(value)
            presence = .saved
            keyStatus = ""
        } catch {
            refresh()
            keyStatus = ready ? "A key was already saved. It hasn’t been replaced." : "Couldn’t save. Check Keychain access."
        }
    }

    func forget() {
        do {
            try store.forget()
            onForget()
            presence = .missing
            keyStatus = "Saved key removed."
        } catch { keyStatus = "Couldn’t remove the saved key." }
    }

    func takeKey() -> String? {
        // Only read the secret on an explicit start or a one-call phone grant.
        do {
            let token = try store.load()
            presence = .saved
            keyStatus = ""
            return token
        } catch {
            refresh()
            keyStatus = presence == .missing ? "Save your OpenAI API key to start Live." : "Couldn’t read the key. Unlock Keychain and try again."
            return nil
        }
    }
}
