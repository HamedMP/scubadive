import AVFoundation
import Combine
import UIKit

@MainActor final class Session: ObservableObject {
    enum Phase { case idle, pairing, muted, starting, live, reconnecting }
    @Published private(set) var phase: Phase = .idle
    @Published private(set) var code = ""
    @Published private(set) var partner = ""
    @Published private(set) var message = ""
    @Published private(set) var levels = [Double](repeating: 0, count: 29)
    @Published private(set) var screenAvailable = false
    @Published private(set) var viewing = false
    @Published private(set) var frame: UIImage?
    @Published var backgroundVoice = false

    private struct Reply: Decodable { let key: String; let screen: Bool? }
    private var link: Transport?
    private var generation = UUID()
    private var key = ""
    private let mic = Microphone()
    private var foreground = true
    private var turn = 0
    private var seq = 0
    private var inFlight = 0
    private var lastPacket = Date()
    private var watchdog: Task<Void, Never>?
    private var heartbeat: Task<Void, Never>?
    private var viewer: Task<Void, Never>?

    var connected: Bool { phase == .muted || phase == .starting || phase == .live }

    init() {
        #if DEBUG && targetEnvironment(simulator)
        if CommandLine.arguments.contains(where: { $0.hasPrefix("--scuba-") }) { return }
        #endif
        guard let saved = PairingStore.read() else { return }
        key = saved.key
        screenAvailable = saved.screen
        phase = .reconnecting
        message = "Still paired. Open Scubadive on your laptop."
        _ = connect(origin: saved.origin, secret: key, paired: true)
        checkConnection()
        Task { await ping() }
    }

    private func checkConnection() {
        turn = Int(Date().timeIntervalSince1970 * 1000)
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
                self.end("Your laptop unpaired this phone.")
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
                let saved = PairingStore(key: reply.key, origin: invite.origin, screen: reply.screen == true)
                if !saved.save() { message = "Couldn’t save this pairing. Keep the app open." }
                key = reply.key
                code = ""
                phase = .muted
                updateScreen(saved.screen)
                checkConnection()
            } catch {
                if generation == id { end("Couldn’t pair. Check the connection and scan a fresh code.") }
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
        guard let link, !key.isEmpty, pingID == nil, foreground || phase == .live else { return }
        let id = UUID()
        pingID = id
        defer { if pingID == id { pingID = nil } }
        let response = try? await link.request("/ping", headers: headers(), body: nil)
        guard pingID == id else { return }
        if response?.0 == 204 {
            if phase == .reconnecting {
                phase = .muted
                message = "Reconnected. Tap to unmute."
            }
            if let shared = (link as? DirectLink)?.screenAvailable { updateScreen(shared) }
        } else if response?.0 == 401 || response?.0 == 403 {
            end("Session expired. Scan a new code.")
        } else { lost() }
    }

    private func lost() {
        guard connected || phase == .reconnecting else { return }
        hideScreen()
        mute()
        phase = .reconnecting
        message = "Your mic is off. Check your laptop and network."
    }

    func setForeground(_ active: Bool) {
        foreground = active
        if !active {
            hideScreen()
            if phase == .starting || !backgroundVoice { mute() }
            return
        }
        if phase == .muted { phase = .reconnecting }
        Task { await ping() }
    }

    func toggle() {
        if phase == .live || phase == .starting { mute(); return }
        guard foreground, phase == .muted, let link else { return }
        turn += 1
        let current = turn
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
                let (status, _) = try await link.request("/start", headers: headers(current), body: nil)
                guard current == turn, phase == .starting else { return }
                guard status == 204 else {
                    switch status {
                    case 423: mute("Resume laptop audio first.")
                    case 424: mute("Open Skydive on your Mac and leave it muted. Then tap the mic again.")
                    default: mute("Check the microphone on your laptop.")
                    }
                    return
                }
                seq = 0
                inFlight = 0
                try mic.start { [weak self] bytes, level in
                    self?.upload(bytes, level: level, current: current)
                }
                phase = .live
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
                if current == turn, phase == .starting { mute("Couldn’t start audio. Check your phone and laptop.") }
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
        watchdog?.cancel()
        mic.stop()
        levels = Array(repeating: 0, count: levels.count)
        message = notice
        let auth = headers(turn)
        let current = turn
        Task {
            let result = try? await link.request("/mute", headers: auth, body: nil)
            if result?.0 != 204, turn == current, phase == .muted {
                message = "Phone muted. Check your laptop’s microphone."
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
        guard let link, connected, foreground, screenAvailable, !viewing else { return }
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

    func end(_ notice: String = "Unpaired.") {
        if !key.isEmpty { PairingStore.forget() }
        generation = UUID()
        pingID = nil
        heartbeat?.cancel()
        hideScreen()
        mute()
        if let link {
            if key.isEmpty { link.close() }
            else {
                let auth = headers()
                Task {
                    _ = try? await link.request("/end", headers: auth, body: nil)
                    link.close()
                }
            }
        }
        link = nil
        key = ""
        code = ""
        backgroundVoice = false
        screenAvailable = false
        message = notice
        phase = .idle
    }
}
