
// Included only in the offline Mac preview executable. No system input,
// network requests, user history or app launches are needed in CI.
extension LiveSession {
    private static var launches: [(app: URL, page: URL?)] = []
    private var desktopReady: Bool { true }
    private func activate(_ url: URL, page: URL? = nil) async throws -> Bool {
        Self.launches.append((url, page))
        return true
    }

    func checkBrowserGoal() async throws {
        let session = LiveSession()
        session.phase = .talking
        session.allowDesktop = true
        session.textMode = false
        session.wire = LiveProtocol(desktop: true, memory: false, behavior: .init(approvals: .handsFree), streamInputs: true)
        let workspace = LiveWorkspace.shared
        let key = NSApp.keyWindow
        workspace.present(LiveCanvas(title: "Plan", text: "Draft", style: .numbered, items: [], drawing: []))
        defer { workspace.clear() }
        guard let panel = NSApp.windows.first(where: { $0.isVisible && $0.title == "Scubadive Canvas" })
        else { fatalError("Missing Canvas") }
        precondition(!panel.canBecomeKey && !panel.canBecomeMain && NSApp.keyWindow === key)

        // A visible browser behind our UI is not a valid keyboard target.
        for frame in [0, 1] {
            let press: JSON = ["type": "keypress", "keys": ["command", "t"]]
            let reply = try await session.process(.desktop("tab", frame, [press]))
            let item = reply["item"] as! JSON
            let data = Data((item["output"] as! String).utf8)
            let fields = try JSONSerialization.jsonObject(with: data) as! JSON
            precondition(fields["applied"] as? Bool == false && (fields["reason"] as? String)?.contains("open_browser") == true)
            precondition(session.review == nil && session.snapshotID == 0)
        }

        func say(_ text: String, _ ms: Int) {
            session.handle(["type": "session.input_transcript.delta", "delta": text, "start_ms": ms, "end_ms": ms + 100])
        }
        say("Cool. Awesome. Uh, ", 0)
        say("let’s go to 20", 150)
        say("48 game ", 300)
        session.handle(["type": "session.delegation.created", "delegation_id": "game"])
        await session.shortcutTask?.value
        await session.command?.value
        guard session.spoken.isEmpty, Self.launches.count == 1, let opened = Self.launches.first,
              opened.app == LiveApp.destination(nil), opened.page?.absoluteString == "https://play2048.co/"
        else { fatalError("Expected exactly one 2048 URL in the default browser") }
        let item: JSON = ["type":"function_call", "name":"open_browser", "arguments":"{}", "call_id":"late", "status":"completed"]
        session.handle(["type":"response.event", "delegation_id":"game",
                        "event":["type":"response.output_item.done", "item":item]])
        precondition(session.command == nil && !session.working && session.phase == .talking)
        say("Open my browser", 2000)
        say(" history", 2200)
        precondition(session.shortcutTask == nil)
        say("Uh, don't open 2048", 4000)
        precondition(session.shortcutTask == nil && Self.launches.count == 1)
        precondition(!panel.isKeyWindow && NSApp.keyWindow === key)
        say("Can you open in a new tab chess.com", 6000)
        let site: JSON = ["type":"open_site","host":"chess.com"]
        _ = try await session.process(.desktop("mismatch", 0, [["type":"open_site","host":"other.org"]]))
        precondition(Self.launches.count == 1)
        _ = try await session.process(.desktop("site", 0, [site]))
        _ = try await session.process(.desktop("duplicate", 0, [site]))
        precondition(Self.launches.count == 2 && Self.launches.last?.page?.absoluteString == "https://chess.com/")
        say("Check the weather from my ", 8000)
        say("terminal.", 8200)
        let refusal = try await session.process(.openBrowser("wrong-method"))
        let result = refusal["item"] as! JSON
        precondition((result["output"] as? String)?.contains("Shell commands are unavailable") == true)
        precondition(Self.launches.count == 2)
        say("Actually, use a browser instead.", 10000)
        precondition(!session.terminalRequired)
        print("PASS required terminal method prevents alternate launch and clears on correction")
        print("PASS voice to default browser URL, Canvas focus, recovery, correction and no duplicate launch")
    }
}
