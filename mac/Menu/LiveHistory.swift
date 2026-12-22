import AppKit
import CryptoKit
import LocalAuthentication
import Security

/// One encrypted file per call. Only opt-in, bounded user excerpts are eligible for recall.
@MainActor final class LiveHistory: ObservableObject {
    static let shared = LiveHistory()
    enum Kind: String, Codable {
        case user, assistant, app, session, action, approval, result, error, diagnostic
    }
    struct Entry: Identifiable, Codable {
        var id = UUID()
        var time: Date
        let kind: Kind
        var text: String
        var startMS: Int?
        var endMS: Int?
    }
    struct Record: Identifiable, Codable {
        var id = UUID()
        var started = Date()
        var ended: Date?
        let mode: String
        var outcome = "Connecting"
        var events: [Entry] = []
    }

    private let folder: URL
    private let defaults: UserDefaults
    private let getKey: (Bool) throws -> SymmetricKey
    private var key: SymmetricKey?
    private var active: UUID?
    private var lastApp: String?
    private var origin = Date()
    private var pending: Task<Void, Never>?
    private var speech = [Kind: Int]()
    private var eventIDs = Set<String>()
    private static let preference = "live.history.enabled"
    @Published private(set) var sessions = [Record]()
    @Published private(set) var errorMessage = ""
    @Published var enabled: Bool {
        didSet { defaults.set(enabled, forKey: Self.preference) }
    }

    private static func historyKey(create: Bool) throws -> SymmetricKey {
        let query: [String: Any] = [
            kSecClass as String: kSecClassGenericPassword,
            kSecAttrService as String: "dev.scubadive.menu.history",
            kSecAttrAccount as String: "local-aes-v1",
            kSecAttrSynchronizable as String: false
        ]
        let ctx = LAContext()
        ctx.interactionNotAllowed = true
        var read = query
        read[kSecUseAuthenticationContext as String] = ctx
        read[kSecReturnData as String] = true
        var result: CFTypeRef?
        let status = SecItemCopyMatching(read as CFDictionary, &result)
        if status == errSecSuccess, let bytes = result as? Data, bytes.count == 32 {
            return SymmetricKey(data: bytes)
        }
        guard create, status == errSecItemNotFound else { throw Failure.unavailable }
        let fresh = SymmetricKey(size: .bits256)
        var item = query
        item[kSecValueData as String] = fresh.withUnsafeBytes { Data($0) }
        item[kSecAttrAccessible as String] = kSecAttrAccessibleWhenUnlockedThisDeviceOnly
        item[kSecAttrLabel as String] = "Scubadive local history"
        guard SecItemAdd(item as CFDictionary, nil) == errSecSuccess else { throw Failure.unavailable }
        return fresh
    }
    private enum Failure: Error { case unavailable }

    init(directory: URL? = nil, defaults: UserDefaults = .standard,
                 keyProvider: ((Bool) throws -> SymmetricKey)? = nil) {
        self.defaults = defaults
        self.enabled = defaults.object(forKey: Self.preference) as? Bool ?? true
        self.getKey = keyProvider ?? { try LiveHistory.historyKey(create: $0) }
        folder = directory ?? FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask)[0]
            .appendingPathComponent("Scubadive/Live History", isDirectory: true)
        load()
    }

    private func files() throws -> [URL] {
        let fm = FileManager.default
        guard fm.fileExists(atPath: folder.path) else { return [] }
        return try fm.contentsOfDirectory(at: folder, includingPropertiesForKeys: nil).filter {
            $0.pathExtension == "scuba" && UUID(uuidString: $0.deletingPathExtension().lastPathComponent) != nil
        }
    }

    private func load() {
        do {
            let paths = try files()
            guard !paths.isEmpty else { return }
            let secret = try getKey(false)
            for url in paths {
                do {
                    let box = try AES.GCM.SealedBox(combined: Data(contentsOf: url))
                    let bytes = try AES.GCM.open(box, using: secret)
                    var record = try JSONDecoder().decode(Record.self, from: bytes)
                    guard record.id.uuidString == url.deletingPathExtension().lastPathComponent else { throw Failure.unavailable }
                    if record.ended == nil {
                        record.ended = record.events.map(\.time).max() ?? record.started
                        record.outcome = "Interrupted"
                    }
                    sessions.append(record)
                } catch { errorMessage = "A damaged or unreadable session was skipped." }
            }
            sessions.sort { $0.started > $1.started }
        } catch { errorMessage = "History unavailable. Unlock Keychain and reopen Scubadive." }
    }

    private func path(_ id: UUID) -> URL {
        folder.appendingPathComponent(id.uuidString).appendingPathExtension("scuba")
    }

    private func schedule() {
        guard pending == nil else { return }
        pending = Task { [weak self] in
            do { try await Task.sleep(for: .milliseconds(750)) } catch { return }
            self?.flush()
        }
    }

    private func flush() {
        pending?.cancel()
        pending = nil
        guard let active, let record = sessions.first, record.id == active else { return }
        do {
            if key == nil {
                let paths = try files()
                try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true,
                                                        attributes: [.posixPermissions: 0o700])
                key = try getKey(paths.isEmpty)
            }
            guard let key, let sealed = try AES.GCM.seal(JSONEncoder().encode(record), using: key).combined
            else { throw Failure.unavailable }
            try sealed.write(to: path(active), options: .atomic)
            try FileManager.default.setAttributes([.posixPermissions: 0o600], ofItemAtPath: path(active).path)
        } catch { errorMessage = "Couldn’t save this session. Check disk space and unlock Keychain." }
    }

    func delete(_ id: UUID) {
        guard active == nil, sessions.contains(where: { $0.id == id }) else { return }
        do {
            if FileManager.default.fileExists(atPath: path(id).path) { try FileManager.default.removeItem(at: path(id)) }
            sessions.removeAll { $0.id == id }
        } catch { errorMessage = "Couldn’t delete this session." }
    }

    func clear() {
        guard active == nil else { return }
        do {
            for url in try files() { try FileManager.default.removeItem(at: url) }
            sessions.removeAll()
            errorMessage = ""
        } catch {
            sessions.removeAll()
            load()
            errorMessage = "Couldn’t remove all history."
        }
    }

    func start(screen: Bool, phone: Bool = false, iPhoneTarget: Bool = false) {
        guard enabled, active == nil else { return }
        let new = Record(mode: iPhoneTarget ? "Mac → iPhone" : phone ? "iPhone + Mac screen" : screen ? "Mac + screen" : "Mac microphone")
        active = new.id
        origin = new.started
        sessions.insert(new, at: 0)
        add(.session, "Connecting · " + new.mode)
        let build = Bundle.main.object(forInfoDictionaryKey: "CFBundleVersion") as? String ?? "development"
        diagnostic("Mac build \(build) · \(ProcessInfo.processInfo.operatingSystemVersionString) · \(new.mode)")
        diagnostic(iPhoneTarget ? "WebSocket · iPhone frames" : phone ? "WebRTC via phone + sideband" : screen ? "WebRTC · primary screen" : "WebSocket · audio only")
        flush()
    }

    func connected() {
        guard active != nil else { return }
        origin = Date()
        sessions[0].outcome = "Live"
        add(.session, "Connected")
    }

    func finish(_ message: String) {
        guard active != nil else { return }
        let normal = message.isEmpty || message == "Live ended."
        add(normal ? .session : .error, normal ? "Live ended" : message)
        diagnostic(normal ? "Session ended" : "Session ended with an error")
        sessions[0].outcome = normal ? "Ended" : Self.clean(message)
        sessions[0].ended = Date()
        flush()
        key = nil
        active = nil
        lastApp = nil
        speech.removeAll()
        eventIDs.removeAll()
    }

    static func clean(_ input: String) -> String {
        input.replacingOccurrences(of: #"(?i)(?:sk-[a-z0-9_-]{6,}|bearer\s+\S+|data:image/\S+)"#,
                                   with: "[redacted]", options: .regularExpression)
    }

    func add(_ kind: Kind, _ text: String) {
        guard active != nil, !text.isEmpty else { return }
        sessions[0].events.append(Entry(time: Date(), kind: kind, text: Self.clean(text)))
        if kind == .user { speech.removeValue(forKey: .user) }
        schedule()
    }

    // Derive candidates on demand. Deleting a record removes its candidates.
    // No assistant output, tool results, screenshots or active-call data.
    func recallCandidates(now: Date = Date()) -> [String] {
        guard enabled else { return [] }
        var result = [String]()
        let cutoff = now.addingTimeInterval(-30 * 86400)
        for record in sessions.prefix(21) where record.ended != nil && record.started >= cutoff {
            var count = 0
            for event in record.events.reversed().lazy.filter({ $0.kind != .diagnostic }).prefix(600) where event.kind == .user {
                let text = event.text.trimmingCharacters(in: .whitespacesAndNewlines)
                guard LiveContext.safe(text), !result.contains(text) else { continue }
                result.append(text)
                count += 1
                if count == 4 { break }
            }
        }
        return result
    }

    enum TabShortcut: String, CaseIterable {
        func note(for app: String) -> String {
            let pair: String
            switch self {
            case .optionArrows: pair = "⌥⌘↓ next, ⌥⌘↑ previous"
            case .brackets: pair = "⇧⌘] next, ⇧⌘[ previous"
            case .controlTab: pair = "Control-Tab next, Control-Shift-Tab previous"
            }
            return "\(app) tabs · " + pair
        }

        case optionArrows, brackets, controlTab

        func keys(next: Bool) -> [String] {
            switch self {
            case .optionArrows: return ["command", "option", next ? "down" : "up"]
            case .brackets: return ["command", "shift", next ? "]" : "["]
            case .controlTab: return next ? ["control", "tab"] : ["control", "shift", "tab"]
            }
        }

        // Derive only a closed choice from an explicit correction. No transcript
        // text becomes an action or a new saved note.
        static func correction(_ text: String) -> Self? {
            guard text.utf8.count <= 320 else { return nil }
            let words = text.lowercased().replacingOccurrences(of: "⌘", with: " command ")
                .replacingOccurrences(of: "⌥", with: " option ").replacingOccurrences(of: "↑", with: " up ")
                .replacingOccurrences(of: "↓", with: " down ").replacingOccurrences(of: "⇧", with: " shift ")
                .split(whereSeparator: { !$0.isLetter }).joined(separator: " ")
            guard !words.contains("don t"), !words.contains("not use"), !words.contains("never"),
                  let start = words.range(of: #"\b(?:use|prefer|press|try) "#, options: [.regularExpression, .backwards])
            else { return nil }
            let chord = String(words[start.upperBound...])
            if chord.range(of: #"^(?:(?:cmd|command) (?:option|alt)|(?:option|alt) (?:cmd|command)) (?:arrow )?(?:down|up)\b"#, options: .regularExpression) != nil { return .optionArrows }
            if chord.range(of: #"^(?:cmd|command) shift (?:left |right )?bracket\b"#, options: .regularExpression) != nil { return .brackets }
            if chord.range(of: #"^(?:ctrl|control) (?:shift )?tab\b"#, options: .regularExpression) != nil { return .controlTab }
            return nil
        }
    }

    // Use completed caller turns only. Never copy assistant replies, tool
    // results, window titles, or dictation into persistent preferences.
    static func lessons(_ record: Record) -> [String] {
        var app = "", tabs: Date?, notes = [String]()
        for event in record.events.reversed().lazy.filter({ $0.kind != .diagnostic }).prefix(600).reversed() {
            if event.kind == .app { app = event.text; tabs = nil }
            guard event.kind == .user else { continue }
            let text = event.text.trimmingCharacters(in: .whitespacesAndNewlines)
            if text.range(of: #"(?i)\btabs?\b"#, options: .regularExpression) != nil { tabs = event.time }
            if let tabs, (0...60).contains(event.time.timeIntervalSince(tabs)),
               !app.isEmpty, app.utf8.count <= 60, app.allSatisfy({ $0.isLetter || " -".contains($0) }),
               let shortcut = TabShortcut.correction(text) {
                notes.removeAll { $0.hasPrefix(app + " tabs · ") }
                notes.append(shortcut.note(for: app))
            } else if LiveContext.safe(text),
                      text.range(of: #"(?i)^(?:remember (?:that )?)?(?:i (?:prefer|always use|usually use|keep|usually save)|my (?:default|preferred) (?:browser|editor|language) is) "#, options: .regularExpression) != nil,
                      !text.contains("?") {
                notes.append(text)
            }
        }
        return notes
    }

    func app(_ name: String?) {
        guard active != nil, let name, lastApp != name else { return }
        lastApp = name
        add(.app, name)
    }

    // Only fixed stage names, codes and numeric counters go here. Never log
    // raw events, tool arguments, server messages, headers or session IDs.
    func diagnostic(_ text: String) { add(.diagnostic, text) }

    func diagnostics(for record: Record) -> String {
        let format = ISO8601DateFormatter()
        format.formatOptions = [.withInternetDateTime, .withFractionalSeconds]
        return record.events.filter { $0.kind == .diagnostic }.map {
            format.string(from: $0.time) + "  " + $0.text
        }.joined(separator: "\n")
    }

    func transcript(_ kind: Kind, event: [String: Any]) {
        guard active != nil, kind == .user || kind == .assistant,
              let text = event["delta"] as? String, !text.isEmpty else { return }
        if let id = event["event_id"] as? String, !eventIDs.insert(id).inserted { return }
        let start = (event["start_ms"] as? Int).flatMap { (0...86_400_000).contains($0) ? $0 : nil }
        let end = (event["end_ms"] as? Int).flatMap { (0...86_400_000).contains($0) ? $0 : nil }
        let time = start.map { origin.addingTimeInterval(Double($0) / 1000) } ?? Date()
        // Speakers can overlap. Keep their turns independent of each other and
        // of any approval/diagnostic events between consecutive fragments.
        if let i = speech[kind], let start, let last = sessions[0].events[i].endMS,
           start >= last && start - last <= 1500 {
            let whole = sessions[0].events[i].text + text
            sessions[0].events[i].text = Self.clean(whole)
            sessions[0].events[i].endMS = end
        } else {
            let entry = Entry(time: time, kind: kind, text: Self.clean(text), startMS: start, endMS: end)
            let i = sessions[0].events.lastIndex(where: { $0.time <= time }).map { $0 + 1 } ?? 0
            sessions[0].events.insert(entry, at: i)
            speech = speech.mapValues { $0 >= i ? $0 + 1 : $0 }
            speech[kind] = i
        }
        schedule()
    }
}
