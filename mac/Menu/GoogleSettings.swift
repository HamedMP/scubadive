import SwiftUI
import Network
import UniformTypeIdentifiers

/// A temporary IPv4 loopback endpoint for Google's Desktop OAuth client.
/// All callbacks and cleanup run on the main queue.
@MainActor private final class GoogleCallback {
    private var redirect = ""
    private var closed = false
    private var result: Result<String, Error>?
    private var connections = [ObjectIdentifier: NWConnection]()

    func authorize(_ login: LiveGoogle.Login) async throws {
        try Task.checkCancellation()
        let code = try await listen(login)
        try Task.checkCancellation()
        try await login.finish(code, redirect: redirect)
    }

    private func listen(_ login: LiveGoogle.Login) async throws -> String {
        let parameters = NWParameters.tcp
        parameters.requiredLocalEndpoint = .hostPort(host: "127.0.0.1", port: .any)
        let listener = try NWListener(using: parameters)
        defer { stop(listener) }
        listener.stateUpdateHandler = { [weak self, weak listener] state in
            Task { @MainActor in
                guard let self, let listener, !self.closed, self.result == nil else { return }
                switch state {
                case .ready where self.redirect.isEmpty:
                    guard let port = listener.port else { self.result = .failure(LiveGoogle.Failure.unavailable); return }
                    self.redirect = "http://127.0.0.1:\(port.rawValue)/"
                    guard let url = try? login.authorize(redirect: self.redirect), NSWorkspace.shared.open(url) else {
                        self.result = .failure(LiveGoogle.Failure.unavailable)
                        return
                    }
                case .failed: self.result = .failure(LiveGoogle.Failure.unavailable)
                default: break
                }
            }
        }
        listener.newConnectionHandler = { [weak self] connection in
            Task { @MainActor in
                guard let self, !self.closed, self.connections.count < 8, self.result == nil else { connection.cancel(); return }
                self.connections[ObjectIdentifier(connection)] = connection
                connection.start(queue: .main)
                self.receive(connection, login, Data())
            }
        }
        listener.start(queue: .main)
        let deadline = ContinuousClock.now.advanced(by: .seconds(180))
        while result == nil, ContinuousClock.now < deadline {
            try await Task.sleep(for: .milliseconds(150))
        }
        try Task.checkCancellation()
        guard let result else { throw LiveGoogle.Failure.authorization }
        return try result.get()
    }

    private func stop(_ listener: NWListener) {
        closed = true
        listener.cancel()
        for connection in connections.values { connection.cancel() }
        connections.removeAll()
    }

    private func receive(_ connection: NWConnection, _ login: LiveGoogle.Login, _ prior: Data) {
        connection.receive(minimumIncompleteLength: 1, maximumLength: 8192) { [weak self] part, _, done, error in
            Task { @MainActor in
                let id = ObjectIdentifier(connection)
                guard let self, self.connections[id] != nil else { connection.cancel(); return }
                let data = prior + (part ?? Data())
                if self.result == nil, error == nil, data.count <= 8192 {
                    let head = String(decoding: data, as: UTF8.self)
                    if !head.contains("\r\n\r\n") {
                        if !done { self.receive(connection, login, data); return }
                        self.connections.removeValue(forKey: id)
                        connection.cancel()
                        return
                    }
                    let lines = head.components(separatedBy: "\r\n")
                    let words = lines[0].split(separator: " ")
                    if words.count == 3, words[0] == "GET", words[1].hasPrefix("/?"),
                       lines.contains(where: { $0.lowercased() == "host: " + self.redirect.dropFirst(7).dropLast() }) {
                        self.result = Result { try login.code(String(words[1])) }
                        self.connections.removeValue(forKey: id)
                        let page = "HTTP/1.1 200 OK\r\nContent-Type: text/plain\r\nCache-Control: no-store\r\nReferrer-Policy: no-referrer\r\nConnection: close\r\n\r\nReturn to Scubadive to check your connection. You can close this tab."
                        connection.send(content: Data(page.utf8), completion: .contentProcessed { _ in connection.cancel() })
                        return
                    }
                }
                self.connections.removeValue(forKey: id)
                connection.cancel()
            }
        }
    }
}

@MainActor struct GoogleSettings: View {
    let pairID: String?
    @AppStorage(LiveGoogle.phoneKey) private var phone = ""
    @State private var active = LiveGoogle.sources
    @State private var calendar = true
    @State private var gmail = false
    @State private var message = ""
    @State private var task: Task<Void, Never>?

    var body: some View {
        DisclosureGroup("Google Calendar and Gmail") {
            if active.isEmpty {
                Toggle("Primary calendar", isOn: $calendar).disabled(task != nil)
                Toggle("Gmail search", isOn: $gmail).disabled(task != nil)
                Text("Choose Google’s Desktop OAuth client JSON. Use your browser to sign in. Scubadive stores the connection in Mac Keychain.")
                    .font(.caption).foregroundStyle(.secondary)
                if task == nil {
                    HStack {
                        Button("Choose JSON and connect…", action: connect).disabled(!calendar && !gmail)
                        Link("Setup guide", destination: URL(string: "https://github.com/HamedMP/scubadive/blob/main/docs/google-tools.md")!)
                    }
                } else {
                    HStack {
                        ProgressView().controlSize(.small)
                        Text("Waiting for Google…")
                        Button("Cancel") { task?.cancel() }
                    }
                }
            } else {
                Label(active.map { $0 == .calendar ? "Calendar" : "Gmail" }.joined(separator: " and ") + " connected", systemImage: "checkmark.circle")
                Toggle("Allow requests from this paired iPhone", isOn: Binding(
                    get: { pairID != nil && !phone.isEmpty && phone == pairID },
                    set: { phone = $0 ? pairID ?? "" : "" }
                )).disabled(pairID == nil)
                HStack {
                    Button("Disconnect on this Mac", role: .destructive) {
                        do {
                            try LiveGoogle.disconnect()
                            active = []
                            message = "Disconnected locally. Remove access in Google to revoke your grant."
                        } catch { message = "Couldn’t remove the connection from Keychain." }
                    }
                    Link("Manage access", destination: URL(string: "https://myaccount.google.com/connections")!)
                }
            }
            Text("Each read asks before sharing event titles and times or mail senders, subjects and dates with OpenAI. Gmail search requires read access to mail. Scubadive only retrieves headers.")
                .font(.caption).foregroundStyle(.secondary)
            if !message.isEmpty { Text(message).font(.callout) }
        }
        .onDisappear { task?.cancel() }
    }

    private func connect() {
        let panel = NSOpenPanel()
        panel.allowedContentTypes = [.json]
        panel.allowsMultipleSelection = false
        guard panel.runModal() == .OK, let file = panel.url else { return }
        let selected = LiveGoogle.Source.allCases.filter { $0 == .calendar ? calendar : gmail }
        message = ""
        task = Task {
            defer { task = nil }
            do {
                guard file.isFileURL, let size = try file.resourceValues(forKeys: [.fileSizeKey]).fileSize,
                      size <= 16384 else { throw LiveGoogle.Failure.invalid }
                let client = try LiveGoogle.Client(file: Data(contentsOf: file))
                let login = LiveGoogle.Login(client: client, sources: selected)
                let callback = GoogleCallback()
                // The listener closures capture weakly. Own it across every suspension.
                defer { withExtendedLifetime(callback) {} }
                try await callback.authorize(login)
                active = LiveGoogle.sources
            } catch is CancellationError {
                message = ""
            } catch LiveGoogle.Failure.keychain {
                message = "Couldn’t save the connection in Mac Keychain."
            } catch {
                message = "Couldn’t connect. Check the Desktop client JSON and grant the selected read permissions."
            }
        }
    }
}
