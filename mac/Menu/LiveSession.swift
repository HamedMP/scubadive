import AppKit
import AVFoundation

private final class LiveNetworkPolicy: NSObject, URLSessionTaskDelegate {
    func urlSession(_ session: URLSession, task: URLSessionTask,
                    willPerformHTTPRedirection response: HTTPURLResponse,
                    newRequest request: URLRequest,
                    completionHandler: @escaping (URLRequest?) -> Void) {
        completionHandler(nil)
    }
}

@MainActor final class LiveSession: ObservableObject {
    static let shared = LiveSession()
    enum Phase { case idle, connecting, talking, closing }
    typealias JSON = LiveProtocol.JSON
    struct Review: Identifiable {
        let id = UUID()
        let title: String
        let detail: String
        let approve: String
        let preview: LiveDesktop.Preview?
    }

    @Published private(set) var phase: Phase = .idle
    @Published private(set) var muted = false
    @Published private(set) var changingMic = false
    @Published private(set) var status = ""
    @Published private(set) var heard = ""
    @Published private(set) var spoken = ""
    @Published private(set) var review: Review?
    @Published private(set) var memory = LiveMemory(UserDefaults.standard.stringArray(forKey: LiveMemory.key) ?? [])
    @Published var allowDesktop = false
    @Published var allowMemory = false
    @Published var allowBrowsing = false
    private var lastHeard = 0
    private var lastSpoken = 0
    @Published private(set) var since = Date()
    var secondsRemaining: Int { max(0, 600 - Int(Date().timeIntervalSince(since))) }
    private var idleStatus: String { muted ? "Muted · Session still active" : "Listening" }
    private var working = false {
        didSet { if phase == .talking { status = working ? "Working" : idleStatus } }
    }
    private var wire = LiveProtocol(desktop: false, memory: false)
    private var desktop = LiveDesktop()
    private let audio = LiveAudio()
    private var rtc: LiveRTC?
    private var network: URLSession?
    private var socket: URLSessionWebSocketTask?
    private var run = UUID()
    private var opening: Task<Void, Never>?
    private var reader: Task<Void, Never>?
    private var writer: Task<Void, Never>?
    private var deadline: Task<Void, Never>?
    private var command: Task<Void, Never>?
    private var snapshotTimer: Task<Void, Never>?
    private var decision: CheckedContinuation<Bool, Never>?
    private var muteID: String?
    private var muteTimer: Task<Void, Never>?
    private var outbound: [(String, Bool)] = []
    private var finishMessage = ""
    private init() {}

    func forget(_ value: String) {
        memory.remove(value)
        UserDefaults.standard.set(memory.notes, forKey: LiveMemory.key)
    }

    private func arm(_ seconds: Int, _ action: @escaping @MainActor () -> Void) {
        deadline?.cancel()
        deadline = Task {
            do { try await Task.sleep(for: .seconds(seconds)) } catch { return }
            action()
        }
    }

    func start(key: String) {
        guard phase == .idle else { return }
        let token = key.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !token.isEmpty, token.utf8.allSatisfy({ (33...126).contains($0) }) else {
            status = "Enter your OpenAI API key."
            return
        }
        let id = UUID()
        run = id
        wire = LiveProtocol(desktop: allowDesktop, memory: allowMemory, browsing: allowBrowsing)
        memory = LiveMemory(memory.notes)
        desktop = LiveDesktop()
        phase = .connecting
        status = "Checking access…"
        finishMessage = ""
        opening = Task {
            guard await AVCaptureDevice.requestAccess(for: .audio) else {
                if run == id { finish("Allow Scubadive in Privacy & Security → Microphone.") }
                return
            }
            guard run == id, phase == .connecting else { return }
            if wire.desktop {
                guard CGPreflightScreenCaptureAccess() || CGRequestScreenCaptureAccess() else {
                    finish("Allow Screen Recording for Scubadive and reopen the app.")
                    return
                }
                guard AXIsProcessTrustedWithOptions(["AXTrustedCheckOptionPrompt": true] as CFDictionary) else {
                    finish(ControlPermission.guidance)
                    return
                }
            }
            guard run == id, phase == .connecting else { return }
            if wire.desktop {
                let peer = LiveRTC()
                rtc = peer
                status = "Connecting with screen sharing…"
                arm(35) { self.finish("Screen connection timed out.") }
                guard let session = wire.start()["session"] as? JSON else { finish("Configuration failed."); return }
                do {
                    try await peer.connect(key: token, session: session, onEvent: { [weak self = self] event in
                        if self?.run == id { self?.handle(event) }
                    }, onFailure: { [weak self = self] message in
                        if self?.run == id { self?.finish(message) }
                    })
                } catch {
                    if run == id { finish("Couldn’t start a screen call. Check network and project access.") }
                }
            } else {
                connect(token, id: id)
            }
            guard run == id else { return }
            opening = nil
        }
    }

    private func connect(_ token: String, id: UUID) {
        let config = URLSessionConfiguration.ephemeral
        config.urlCache = nil
        config.httpCookieStorage = nil
        config.urlCredentialStorage = nil
        let client = URLSession(configuration: config, delegate: LiveNetworkPolicy(), delegateQueue: nil)
        network = client
        var request = URLRequest(url: URL(string: "wss://api.openai.com/v1/live/sessions")!)
        request.setValue("Bearer " + token, forHTTPHeaderField: "Authorization")
        let ws = client.webSocketTask(with: request)
        ws.maximumMessageSize = 8 * 1024 * 1024
        socket = ws
        status = "Connecting to GPT-Live…"
        arm(20) { self.finish("Connection timed out. Check network and API access.") }
        ws.resume()
        reader = Task {
            do {
                while run == id {
                    let packet = try await ws.receive()
                    guard run == id else { return }
                    guard case let .string(text) = packet,
                          let event = try JSONSerialization.jsonObject(with: Data(text.utf8)) as? JSON else {
                        finish("Unexpected Live message.")
                        return
                    }
                    handle(event)
                }
            } catch {
                if run == id { transportFailed() }
            }
        }
        send(wire.start())
    }

    // One writer preserves event ordering. Never replay a backlog of speech
    // or retry a tool on a new connection.
    private func send(_ event: JSON) {
        if let rtc {
            if !rtc.send(event) { finish("Couldn’t deliver a Live event. Session closed.") }
            return
        }
        guard let ws = socket else { return }
        let packet = event["type"] as? String == "session.input_audio.append"
        guard outbound.count < 24, let bytes = try? JSONSerialization.data(withJSONObject: event) else {
            finish("Connection too slow. Live stopped.")
            return
        }
        outbound.append((String(decoding: bytes, as: UTF8.self), packet))
        guard writer == nil else { return }
        let id = run
        writer = Task {
            do {
                while run == id, !outbound.isEmpty {
                    let (text, _) = outbound.removeFirst()
                    try await ws.send(.string(text))
                }
                if run == id { writer = nil }
            } catch {
                if run == id { transportFailed() }
            }
        }
    }

    private func transportFailed() {
        let statusCode = (socket?.response as? HTTPURLResponse)?.statusCode
        switch statusCode {
        case 401, 403: finish("Check the API key and GPT-Live project access.")
        case 429: finish("API rate or spending limit reached.")
        default: finish("Live disconnected. Final usage unconfirmed.")
        }
    }

    func submitText(_ raw: String) {
        guard phase == .talking else { return }
        guard !working, command == nil, review == nil else {
            spoken = "Finish the current request first."
            return
        }
        guard let message = LiveProtocol.typed(raw) else {
            spoken = "Enter a shorter message."
            return
        }
        working = true
        heard = String(raw.suffix(240))
        send(message)
        if phase == .talking { send(LiveProtocol.event("response.create")) }
    }

    func toggleMute() {
        guard phase == .talking, !changingMic else { return }
        let event = LiveProtocol.event(muted ? "session.input_audio.unmute" : "session.input_audio.mute")
        changingMic = true
        muteID = event["event_id"] as? String
        rtc?.setMuted(true)
        audio.muted = true
        outbound.removeAll { $0.1 }
        muteTimer = Task {
            do { try await Task.sleep(for: .seconds(5)) } catch { return }
            stop("Couldn’t confirm microphone state.")
        }
        send(event)
    }

    private func handle(_ event: JSON) {
        guard let type = event["type"] as? String else { return }
        if type == "session.closed" {
            finish(finishMessage.isEmpty ? "Live ended." : finishMessage)
            return
        }
        guard phase != .closing else { return }
        if type == "error" {
            let code = (event["error"] as? JSON)?["code"] as? String ?? ""
            let safe = String(code.prefix(50).filter { $0.isLetter || $0.isNumber || $0 == "_" })
            stop("Live request failed. " + safe)
            return
        }
        if type == "session.started", phase == .connecting {
            phase = .talking
            since = Date()
            status = "Listening"
            lastHeard = 0
            lastSpoken = 0
            LivePanel.shared.compact()
            LiveHUD.shared.show()
            arm(600) { self.stop("Ten-minute session limit reached.") }
            if rtc != nil { return }
            audio.muted = false
            do {
                try audio.start(onPacket: { [weak self] pcm in
                    guard let self, self.phase == .talking, !self.audio.muted else { return }
                    self.send(LiveProtocol.event("session.input_audio.append", ["audio": pcm.base64EncodedString()]))
                }, onError: { [weak self] in self?.stop("Audio route interrupted. Check your input and output.") })
            } catch { stop("Audio unavailable. Check your Mac input and output."); return }
            return
        }
        guard phase == .talking else { return }
        switch type {
        case "session.input_audio.muted", "session.input_audio.unmuted":
            guard changingMic, let muteID, event["client_event_id"] as? String == muteID,
                  type == (muted ? "session.input_audio.unmuted" : "session.input_audio.muted") else { return }
            muteTimer?.cancel()
            muted.toggle()
            rtc?.setMuted(muted)
            audio.muted = muted
            changingMic = false
            status = working ? "Working" : idleStatus
        case "session.output_audio.delta":
            if let value = event["delta"] as? String, let data = Data(base64Encoded: value) { audio.play(data) }
        case "session.input_transcript.delta":
            if let start = event["start_ms"] as? Int, start - lastHeard > 1500 { heard = "" }
            lastHeard = event["end_ms"] as? Int ?? lastHeard
            heard = String((heard + (event["delta"] as? String ?? "")).suffix(240))
        case "session.output_transcript.delta":
            if let start = event["start_ms"] as? Int, start - lastSpoken > 1500 { spoken = "" }
            lastSpoken = event["end_ms"] as? Int ?? lastSpoken
            spoken = String((spoken + (event["delta"] as? String ?? "")).suffix(360))
        case "session.delegation.created":
            working = true
        case "response.event":
            do {
                let nested = (event["event"] as? JSON)?["type"] as? String
                if nested == "response.created" { working = true }
                if nested == "response.completed", command == nil { working = false }
                if ["response.failed", "response.cancelled", "response.incomplete"].contains(nested) {
                    stop("The delegated request stopped.")
                    return
                }
                if let call = try wire.call(event) { dispatch(call) }
            } catch LiveProtocol.Failure.limit { stop("Session action limit reached.") }
              catch LiveProtocol.Failure.safety { stop("Safety check required. Complete this step manually.") }
              catch { stop("Unsupported tool request. Live stopped.") }
        default: break
        }
    }

    private func dispatch(_ call: LiveProtocol.Call) {
        guard command == nil else { stop("Concurrent desktop requests blocked."); return }
        let id = run
        working = true
        command = Task {
            do {
                let result = try await process(call)
                guard run == id, phase == .talking, !Task.isCancelled else { return }
                command = nil
                send(result)
                send(LiveProtocol.event("response.create"))
            } catch {
                if run == id, phase == .talking {
                    stop((error as? LocalizedError)?.errorDescription ?? "The requested action couldn’t be verified.")
                }
            }
        }
    }

    private func process(_ call: LiveProtocol.Call) async throws -> JSON {
        try Task.checkCancellation()
        switch call {
        case .desktop(let id, let actions):
            // A standalone wait requests a fresh view without desktop input.
            let wait = actions.count == 1 && actions[0].count == 1 && actions[0]["type"] as? String == "wait"
            if wait { try await Task.sleep(for: .milliseconds(500)) }
            let requiresInput = wait ? false : try await reviewActions(actions)
            try Task.checkCancellation()
            if requiresInput {
                LivePanel.shared.hideForInput()
                defer { LivePanel.shared.restore() }
                try await Task.sleep(for: .milliseconds(150))
                try await desktop.execute(actions)
                try await Task.sleep(for: .milliseconds(300))
            }
            status = "Sharing a primary screen snapshot"
            guard let rtc else { throw LiveProtocol.Failure.invalid }
            let data = try await desktop.screenshot(jpegLimit: rtc.jpegLimit)
            try Task.checkCancellation()
            scheduleExpiry()
            status = working ? "Working" : idleStatus
            return LiveProtocol.result(id, jpeg: data)
        case .openBrowser(let id):
            let allowed = await confirm("Open your default browser?", "This opens the browser app without choosing a website.", button: "Open browser")
            try Task.checkCancellation()
            var opened = false
            if allowed {
                guard let session = CGSessionCopyCurrentDictionary() as? [String: Any],
                      session[kCGSessionOnConsoleKey] as? Bool == true,
                      session["CGSSessionScreenIsLocked"] as? Bool != true else { throw CancellationError() }
                // Resolve the local HTTPS handler. Never open a model-provided URL or run a command.
                if let app = NSWorkspace.shared.urlForApplication(toOpen: URL(string: "https://example.invalid")!) {
                    let configuration = NSWorkspace.OpenConfiguration()
                    configuration.activates = true
                    if let launched = try? await NSWorkspace.shared.openApplication(at: app, configuration: configuration) {
                        opened = !launched.isTerminated
                    }
                }
            }
            return try LiveProtocol.result(id, fields: ["approved": allowed, "opened": opened])
        case .canvas(let id, let canvas):
            LiveWorkspace.shared.present(canvas)
            return try LiveProtocol.result(id, fields: ["displayed": true])
        case .browse(let id, let arguments):
            if let url = try LiveBrowser.preview(arguments) {
                guard await confirm("Visit in Scubadive’s browser?", url, button: "Visit once") else {
                    return try LiveProtocol.result(id, fields: ["approved": false])
                }
            }
            try Task.checkCancellation()
            let browser = LiveWorkspace.shared.browse()
            do {
                let fields = try await browser.run(arguments)
                return try LiveProtocol.result(id, fields: fields)
            } catch {
                return try LiveProtocol.result(id, fields: ["error": "Page unavailable. Ask the user before retrying."])
            }
        case .find(let id, let query):
            let locations = memory.lookup(query)
            return try LiveProtocol.result(id, fields: ["locations": locations])
        case .remember(let id, let text):
            let save = await confirm("Remember this location?", text, button: "Save on Mac")
            try Task.checkCancellation()
            if save {
                memory.add(text)
                UserDefaults.standard.set(memory.notes, forKey: LiveMemory.key)
            }
            return try LiveProtocol.result(id, fields: ["saved": save])
        }
    }

    private func scheduleExpiry() {
        snapshotTimer?.cancel()
        guard let expires = desktop.expires else { return }
        snapshotTimer = Task {
            do { try await ContinuousClock().sleep(until: expires, tolerance: nil) } catch { return }
            guard !Task.isCancelled, desktop.expires == expires else { return }
            desktop.discard()
            if review?.preview != nil {
                stop("Approval expired. Request a fresh screenshot.")
            }
        }
    }

    private func reviewActions(_ actions: [JSON]) async throws -> Bool {
        guard let preview = try desktop.preview(actions) else { return false }
        let allowed = await confirm("Allow these Mac actions?", preview.labels, button: "Allow once", preview: preview)
        try Task.checkCancellation()
        guard allowed else {
            stop("Desktop request declined.")
            throw CancellationError()
        }
        snapshotTimer?.cancel()
        return true
    }

    private func confirm(_ title: String, _ detail: String, button: String,
                         preview: LiveDesktop.Preview? = nil) async -> Bool {
        await withCheckedContinuation { continuation in
            decision = continuation
            review = Review(title: title, detail: detail, approve: button, preview: preview)
            if button != "Open browser" { LivePanel.shared.reveal() }
        }
    }

    func decide(_ id: UUID, allow: Bool) {
        guard let current = review, current.id == id else { return }
        if allow, let expires = current.preview?.expires, expires <= .now {
            stop("Approval expired. Request a fresh screenshot.")
            return
        }
        review = nil
        LivePanel.shared.compact()
        let pending = decision
        decision = nil
        pending?.resume(returning: allow)
    }

    private func stopLocal() {
        snapshotTimer?.cancel()
        snapshotTimer = nil
        working = false
        LiveHUD.shared.hide()
        LiveWorkspace.shared.endCall()
        desktop.discard()
        audio.stop()
        command?.cancel()
        command = nil
        if let review { decide(review.id, allow: false) }
        opening?.cancel()
        muteTimer?.cancel()
        outbound.removeAll()
        heard = ""
        spoken = ""
        allowDesktop = false
        allowMemory = false
        allowBrowsing = false
    }

    func stop(_ message: String = "") {
        guard phase != .idle, phase != .closing else { return }
        if phase != .talking { finish(message); return }
        phase = .closing
        finishMessage = message
        status = "Ending Live…"
        stopLocal()
        arm(15) { self.finish("Live stopped. Final usage unconfirmed.") }
        send(LiveProtocol.event("session.close"))
    }

    func finish(_ message: String = "") {
        run = UUID()
        phase = .idle
        stopLocal()
        deadline?.cancel()
        rtc?.close()
        rtc = nil
        reader?.cancel()
        writer?.cancel()
        writer = nil
        socket?.cancel(with: .normalClosure, reason: nil)
        socket = nil
        network?.invalidateAndCancel()
        network = nil
        muteID = nil
        muted = false
        changingMic = false
        status = message
        if !message.isEmpty && message != "Live ended." { LivePanel.shared.reveal() }
    }
}
