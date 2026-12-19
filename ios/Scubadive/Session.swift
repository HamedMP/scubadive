import AVFoundation
import Combine
import UIKit

@MainActor final class Session: ObservableObject {
    enum Phase { case idle, pairing, muted, starting, live, reconnecting, disconnected }
    enum Mode { case live, pairForLive, phone }
    @Published private(set) var mode: Mode = .live

    enum SkydiveAction: String {
        case muteSkydive = "/skydive/mute"
        case open = "/skydive/open"
        case stop = "/skydive/stop"
        case macInput = "/skydive/input-mac"
        case phoneInput = "/skydive/input-phone"

        var selectsInput: Bool { self == .macInput || self == .phoneInput }
    }
    @Published private(set) var phase: Phase = .idle
    @Published private(set) var code = ""
    @Published private(set) var partner = ""
    @Published private(set) var message = ""
    @Published private(set) var levels = [Double](repeating: 0, count: 29)
    @Published private(set) var screenAvailable = false
    @Published private(set) var viewing = false
    @Published private(set) var frame: UIImage?
    @Published var backgroundVoice = false
    @Published private(set) var skydiveAvailable = false
    @Published private(set) var inputAvailable = false
    @Published private(set) var voiceTools = false
    @Published private(set) var skydiveAction: SkydiveAction?

    private struct Reply: Decodable { let key: String; let screen: Bool?; let skydive: Bool? }
    private var link: Transport?
    private var origin: String?
    private var closing: Task<Void, Never>?
    private var generation = UUID()
    private var key = ""
    private let mic = Microphone()
    private var foreground = true
    private var turn = 0
    private var seq = 0
    private var inFlight = 0
    private var lastPacket = Date()
    @Published private(set) var testing = false
    private var testTimer: Task<Void, Never>?
    private var watchdog: Task<Void, Never>?
    private var heartbeat: Task<Void, Never>?
    private var viewer: Task<Void, Never>?
    private var muteRequest: Task<Bool, Never>?
    private var command: Task<Void, Never>?

    var connected: Bool { phase == .muted || phase == .starting || phase == .live }

    var canOpenLive: Bool {
        skydiveAction == nil && (phase == .idle || phase == .disconnected ||
                                 phase == .muted || phase == .reconnecting)
    }

    var hasMacPairing: Bool { !key.isEmpty && origin == nil }
    var canStartMacLive: Bool { mode == .live && hasMacPairing && canOpenLive }
    var canRequestLive: Bool { canStartMacLive && phase == .muted && link is WebLink }

    func openPhone(pairForLive: Bool = false) {
        guard mode == .live else { return }
        mode = pairForLive && phase == .idle ? .pairForLive : .phone
        if screenAvailable && connected { showScreen() }
    }

    func openLive() {
        guard canOpenLive else { return }
        hideScreen()
        mode = .live
    }

    // Only an explicit Start Live may resume a deliberately disconnected link.
    // Wait for the existing heartbeat to authenticate it without opening a
    // second peer or replaying the paid /live request.
    func prepareMacLive() async throws {
        try Task.checkCancellation()
        guard canStartMacLive, foreground else { throw URLError(.notConnectedToInternet) }
        if phase == .disconnected { reconnect() }
        let deadline = ContinuousClock.now.advanced(by: .seconds(25))
        while phase == .reconnecting && foreground && canStartMacLive {
            guard ContinuousClock.now < deadline else { throw URLError(.timedOut) }
            try await Task.sleep(for: .milliseconds(100))
        }
        try Task.checkCancellation()
        guard canRequestLive, foreground else { throw URLError(.notConnectedToInternet) }
    }

    var liveLink: WebLink? { canRequestLive ? link as? WebLink : nil }

    func requestLive(_ body: Data) async throws -> (Int, Data) {
        guard body.count <= LiveCall.bodyLimit, canRequestLive, foreground, let link = link as? WebLink else {
            throw URLError(.notConnectedToInternet)
        }
        let id = generation
        if let muteRequest, !(await muteRequest.value) { throw URLError(.cannotConnectToHost) }
        try Task.checkCancellation()
        guard id == generation, canRequestLive, foreground else { throw URLError(.cancelled) }
        // The relay can authorize an offer while the user presses Cancel.
        // Drain that one bounded reply and revoke any late Mac session.
        let result = try await Task { try await link.request("/live", headers: [:], body: body) }.value
        guard !Task.isCancelled, id == generation, canRequestLive, foreground else {
            if result.0 == 200, (try? JSONDecoder().decode(LiveCall.Offer.self, from: body))?.controlsMac == true {
                Task { _ = try? await link.request("/live/end", headers: [:], body: nil) }
            }
            throw URLError(.cancelled)
        }
        return result
    }

    init() {
        #if DEBUG && targetEnvironment(simulator)
        if CommandLine.arguments.contains(where: { $0.hasPrefix("--scuba-") }) { return }
        #endif
        guard let saved = PairingStore.read() else { return }
        key = saved.key
        origin = saved.origin
        if saved.disconnected == true {
            phase = .disconnected
            return
        }
        resumePair()
    }

    private func resumePair() {
        phase = .reconnecting
        message = "Still paired. Open Scubadive on your laptop."
        let id = generation
        Task {
            // Let the old connection finish its bounded disconnect first.
            await closing?.value
            guard generation == id, phase == .reconnecting else { return }
            closing = nil
            _ = connect(origin: origin, secret: key, paired: true)
            checkConnection()
            await ping()
        }
    }

    private func checkConnection() {
        turn = max(turn, Int(Date().timeIntervalSince1970 * 1000))
        heartbeat = Task { [weak self] in
            while !Task.isCancelled {
                do { try await Task.sleep(for: .seconds(4)) } catch { break }
                await self?.ping()
            }
        }
    }

    private func connect(origin: String?, secret: String, paired: Bool) -> Transport {
        let id = UUID()
        generation = id
        let transport: Transport
        if let origin = origin {
            transport = DirectLink(origin: origin)
            partner = String(origin.dropFirst(8))
        } else {
            let web = WebLink(secret: secret, paired: paired) { [weak self] in
                guard let self, self.generation == id else { return }
                self.lost()
            }
            web.onUnpair = { [weak self] in
                guard let self, self.generation == id else { return }
                self.forget("Your laptop unpaired this phone.")
            }
            web.onScreen = { [weak self] available in
                guard let self, self.generation == id else { return }
                self.updateScreen(available)
            }
            partner = "scubadive.dev"
            transport = web
        }
        link = transport
        return transport
    }

    func pair(_ text: String) {
        guard phase == .idle else { return }
        guard let invite = Invitation(text) else {
            message = "Use a Scubadive QR, private HTTPS link or the 20-character code."
            return
        }
        let transport = connect(origin: invite.origin, secret: invite.secret, paired: false)
        let id = generation
        code = String(format: "%06d", Int.random(in: 0..<1_000_000))
        let headers = ["Authorization": "Bearer " + invite.secret, "X-Code": code]
        phase = .pairing
        message = ""
        Task { [self] in
            do {
                let (status, data) = try await transport.request("/pair", headers: headers, body: nil)
                guard generation == id else { return }
                let reply = try JSONDecoder().decode(Reply.self, from: data)
                guard status == 200, Invitation.hex(reply.key, count: 64) else { throw URLError(.badServerResponse) }
                origin = invite.origin
                let saved = PairingStore(key: reply.key, origin: origin)
                if !saved.save() { message = "Couldn’t save this pairing. Keep the app open." }
                key = reply.key
                code = ""
                phase = .muted
                if mode == .pairForLive { mode = origin == nil ? .live : .phone }
                skydiveAvailable = reply.skydive == true
                updateScreen(reply.screen == true)
                checkConnection()
                await ping()
            } catch {
                if generation == id { forget("Couldn’t pair. Check the connection and scan a fresh code.") }
            }
        }
    }

    private func headers(_ turn: Int? = nil) -> [String: String] {
        var result = ["Authorization": "Bearer " + key]
        if let turn { result["X-Turn"] = String(turn) }
        return result
    }

    private var pingID: UUID?
    private func ping() async {
        // The Mac serializes app commands with pings and may take several
        // seconds to quit. Resume heartbeats after the bounded command.
        guard let link, !key.isEmpty, pingID == nil, skydiveAction == nil, phase != .starting,
              foreground || phase == .live else { return }
        let id = UUID()
        pingID = id
        defer { if pingID == id { pingID = nil } }
        let response = try? await link.request("/ping", headers: headers(), body: nil)
        guard pingID == id else { return }
        if response?.0 == 204 {
            skydiveAvailable = link.skydiveAvailable
            inputAvailable = link.inputAvailable
            voiceTools = link.voiceTools
            if !skydiveAvailable { cancelCommand() }
            if phase == .reconnecting {
                phase = .muted
                message = "Reconnected. Tap to unmute."
            }
            if let shared = (link as? DirectLink)?.screenAvailable { updateScreen(shared) }
        } else if response?.0 == 401 || response?.0 == 403 {
            forget("Session expired. Scan a new code.")
        } else { lost() }
    }

    private func lost() {
        guard connected || phase == .reconnecting else { return }
        cancelCommand()
        skydiveAvailable = false
        inputAvailable = false
        voiceTools = false
        hideScreen()
        mute()
        phase = .reconnecting
        message = "Your mic is off. Check your laptop and network."
    }

    func setForeground(_ active: Bool) {
        // Returning from an iOS permission sheet never suspended the pairing.
        guard foreground != active else { return }
        foreground = active
        if !active {
            cancelCommand()
            hideScreen()
            if testing || phase == .starting || !backgroundVoice { mute() }
            return
        }
        if phase == .muted, skydiveAction == nil { phase = .reconnecting }
        Task { await ping() }
    }

    func toggle(test: Bool = false) {
        guard mode == .phone else { return }
        guard !test || (voiceTools && phase == .muted) else { return }
        if phase == .live || phase == .starting { mute(); return }
        guard foreground, phase == .muted, skydiveAction == nil, let link else { return }
        turn += 1
        let current = turn
        testing = test
        phase = .starting
        message = ""
        Task { [self] in
            let permitted = await AVAudioApplication.requestRecordPermission()
            guard current == turn, phase == .starting else { return }
            guard permitted else {
                mute("Allow microphone access in Settings to speak.")
                return
            }
            do {
                try await mic.prepare { [weak self] bytes, level in
                    self?.upload(bytes, level: level, current: current)
                }
            } catch {
                if current == turn, phase == .starting {
                    mute((error as? MicError)?.errorDescription ?? "iPhone audio interrupted. Tap to retry.")
                }
                return
            }
            guard current == turn, phase == .starting, foreground else { return }
            do {
                let (status, _) = try await link.request(test ? "/test-start" : "/start", headers: headers(current), body: nil)
                guard current == turn, phase == .starting else { return }
                guard status == 204 else {
                    switch status {
                    case 412: mute("Skydive is already listening or connecting. Choose Mute Skydive, then tap the mic again.")
                    case 423: mute("Resume audio in the Mac menu or laptop browser, then tap the mic again.")
                    case 403: mute("On your Mac, open the dive mask menu → Open Privacy Settings. Enable Scubadive under Device Control and Data Access or Accessibility.")
                    case 422: mute("Couldn’t switch to the virtual mic. Check the Mac input in Scubadive.")
                    case 424: mute("Can’t find the mic button. Open Skydive from this phone and try again.")
                    case 502: mute("Skydive didn’t start listening. Check its connection and account access.")
                    case 409: mute("The Mac closed this audio turn. Tap again.")
                    case 503: mute("Mac audio unavailable. Check the virtual microphone and Accessibility on your Mac.")
                    default: mute("Your laptop declined audio (\(status)). Check the Mac menu.")
                    }
                    return
                }
                seq = 0
                inFlight = 0
                phase = .live
                if test {
                    message = "Speak for 5 seconds. Play the recording on your Mac."
                    testTimer = Task { [weak self] in
                        do { try await Task.sleep(for: .seconds(5)) } catch { return }
                        guard let self, self.turn == current, self.testing else { return }
                        self.mute("Choose Play recording in the Mac menu.")
                    }
                }
                lastPacket = Date()
                watchdog = Task { [weak self] in
                    while !Task.isCancelled {
                        do { try await Task.sleep(for: .milliseconds(200)) } catch { return }
                        guard let self, self.turn == current, self.phase == .live else { return }
                        if Date().timeIntervalSince(self.lastPacket) > 1.1 {
                            self.mute(self.seq == 0
                                ? "No audio from the iPhone mic. Check your audio input and try again."
                                : "Your laptop stopped confirming audio. Check the connection and try again.")
                            return
                        }
                    }
                }
            } catch {
                if current == turn, phase == .starting {
                    mute("No reply from your laptop (\((error as NSError).code)). Check its connection and tap again.")
                }
            }
        }
    }

    private func upload(_ pcm: Data, level: Double, current: Int) {
        guard phase == .live, current == turn, let link else { return }
        levels = Array(levels.dropFirst()) + [level.squareRoot()]
        guard inFlight < 3 else { return }
        inFlight += 1
        seq += 1
        var auth = headers(current)
        auth["X-Seq"] = String(seq)
        Task {
            guard phase == .live, current == turn else { return }
            let response = try? await link.request("/audio", headers: auth, body: pcm)
            guard phase == .live, current == turn else { return }
            inFlight -= 1
            if response?.0 == 204 { lastPacket = Date() }
            else if response?.0 != 202 { mute("Audio stopped. Tap the mic to retry.") }
        }
    }

    func mute(_ notice: String = "") {
        guard phase == .starting || phase == .live, let link else { return }
        phase = .muted
        testTimer?.cancel()
        testing = false
        watchdog?.cancel()
        mic.stop()
        levels = Array(repeating: 0, count: levels.count)
        message = notice
        let auth = headers(turn)
        let current = turn
        let id = generation
        muteRequest = Task {
            let result = try? await link.request("/mute", headers: auth, body: nil)
            if generation == id, turn == current {
                muteRequest = nil
                if result?.0 != 204, phase == .muted, message.isEmpty {
                    message = "Phone muted. Check your laptop’s microphone."
                }
            }
            return result?.0 == 204
        }
    }

    private func cancelCommand() {
        guard command != nil else { return }
        command?.cancel()
        command = nil
        skydiveAction = nil
        message = "Couldn’t confirm the request. Check Skydive on your Mac."
    }

    func runSkydive(_ action: SkydiveAction) {
        guard mode == .phone else { return }
        guard foreground, connected, skydiveAvailable, skydiveAction == nil, let link else { return }
        guard !action.selectsInput || inputAvailable else { return }
        guard action != .muteSkydive || voiceTools else { return }
        skydiveAction = action
        mute()
        message = action == .muteSkydive ? "Muting Skydive…" : action.selectsInput ? "Switching Mac input…" : action == .open ? "Opening Skydive…" : "Stopping Skydive…"
        // Fence the active turn before operating the app. Never retry a
        // command after transport loss or restore the microphone automatically.
        let pendingMute = muteRequest
        if action == .muteSkydive {
            turn += 1
            muteRequest = nil
        }
        let auth = headers(action == .muteSkydive ? turn : nil)
        command = Task {
            defer {
                if !Task.isCancelled {
                    skydiveAction = nil
                    command = nil
                }
            }
            let muted = await pendingMute?.value
            guard !Task.isCancelled, foreground, phase == .muted, skydiveAvailable else { return }
            guard action == .muteSkydive || muted != false else {
                message = "Phone muted. Check your Mac before trying again."
                return
            }
            let response = try? await link.request(action.rawValue, headers: auth, body: nil)
            guard !Task.isCancelled else { return }
            if response?.0 == 204 {
                switch action {
                case .muteSkydive: message = "Skydive muted."
                case .open: message = "Open requested. Tap to unmute."
                case .stop: message = "Skydive quit requested. Your mic is off."
                case .macInput: message = "Built-in microphone selected. Your phone mic is off."
                case .phoneInput: message = "Phone input selected. Tap the mic to speak."
                }
            } else if action.selectsInput {
                message = response?.0 == 423 ? "Resume phone audio in the Mac menu first." :
                    "Couldn’t switch inputs. Check the Mac menu and make sure Skydive is muted."
            } else {
                message = "Couldn’t confirm the request. Check Skydive on your Mac."
            }
        }
    }

    // Both initial menu consent and a later desktop browser grant should
    // surface the image. Never reopen on a duplicate event after manual hide.
    private func updateScreen(_ available: Bool) {
        let newlyShared = available && !screenAvailable
        screenAvailable = available
        if !available { hideScreen() }
        else if newlyShared && foreground { showScreen() }
    }

    func hideScreen() {
        viewer?.cancel()
        viewer = nil
        frame = nil
        viewing = false
    }

    func showScreen() {
        guard mode == .phone, let link, connected, foreground, screenAvailable, !viewing else { return }
        viewing = true
        let auth = headers()
        viewer = Task {
            var failures = 0
            while !Task.isCancelled {
                let started = ContinuousClock.now
                let result = try? await link.request("/frame", headers: auth, body: nil)
                guard !Task.isCancelled else { return }
                if let (status, data) = result, status == 200, data.count <= 2_097_152,
                   let image = UIImage(data: data), image.size.width * image.size.height <= 9_000_000 {
                    frame = image
                    failures = 0
                } else {
                    failures += 1
                    if result?.0 == 403 {
                        updateScreen(false)
                        return
                    }
                    if failures >= 3 || result?.0 == 401 {
                        hideScreen()
                        message = "Screen unavailable. Check sharing on your laptop."
                        return
                    }
                }
                try? await Task.sleep(until: started + .milliseconds(phase == .live ? 350 : 170), clock: .continuous)
            }
        }
    }

    func disconnect() {
        guard connected || phase == .reconnecting, !key.isEmpty else { return }
        let notify = connected
        releaseLink(notify ? "/disconnect" : nil)
        phase = .disconnected
        message = PairingStore(key: key, origin: origin, disconnected: true).save()
            ? "" : "Couldn’t save your preference. The app may reconnect on relaunch."
    }

    func reconnect() {
        guard phase == .disconnected, foreground, !key.isEmpty else { return }
        _ = PairingStore(key: key, origin: origin, disconnected: false).save()
        resumePair()
    }

    func end() {
        forget(phase == .disconnected ? "Unpaired on this iPhone." : "Unpaired.", notify: connected)
    }

    private func forget(_ notice: String, notify: Bool = false) {
        if !key.isEmpty { PairingStore.forget() }
        releaseLink(notify ? "/end" : nil)
        key = ""
        origin = nil
        partner = ""
        message = notice
        phase = .idle
    }

    private func releaseLink(_ path: String?) {
        cancelCommand()
        skydiveAvailable = false
        inputAvailable = false
        voiceTools = false
        generation = UUID()
        pingID = nil
        heartbeat?.cancel()
        heartbeat = nil
        hideScreen()
        // Stop capture synchronously even in background voice mode. The
        // authenticated disconnect itself fences the last turn at the host.
        testTimer?.cancel()
        testing = false
        watchdog?.cancel()
        mic.stop()
        levels = Array(repeating: 0, count: levels.count)
        muteRequest?.cancel()
        muteRequest = nil
        if let link {
            if let path {
                let auth = headers(max(1, turn))
                closing = Task {
                    _ = try? await link.request(path, headers: auth, body: nil)
                    link.close()
                }
            } else {
                link.close()
            }
        }
        link = nil
        code = ""
        backgroundVoice = false
        screenAvailable = false
    }
}
