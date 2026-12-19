import Foundation
import CryptoKit
@preconcurrency import WebRTC

/// Hosted transport. The approved pairing key becomes
/// the next signaling secret. A reconnect never replays requests or audio.
@MainActor
final class WebLink: NSObject, Transport {
    // Both modes share WebRTC's process-wide initialization, never a peer.
    static let factory: RTCPeerConnectionFactory = {
        RTCInitializeSSL()
        return RTCPeerConnectionFactory(encoderFactory: RTCDefaultVideoEncoderFactory(),
                                        decoderFactory: RTCDefaultVideoDecoderFactory())
    }()

    private final class Pending {
        let path: String
        let reply: CheckedContinuation<(Int, Data), Error>
        var timeout: Task<Void, Never>?
        var image = Data()
        var size: Int?
        init(_ path: String, _ reply: CheckedContinuation<(Int, Data), Error>) {
            self.path = path
            self.reply = reply
        }
    }

    private struct Reply: Decodable {
        struct Session: Codable {
            let key: String
            let screen: Bool
            let skydive: Bool?
        }
        let id: UInt32?
        let status: Int?
        let session: Session?
        let live: LiveCall.Answer?
        let screen: Bool?
        let skydive: Bool?
        let input: Bool?
        let voiceTools: Bool?
        let unpaired: Bool?
    }

    var onLiveLost: (() -> Void)?
    var onUnpair: (() -> Void)?
    var onScreen: ((Bool) -> Void)?
    private(set) var skydiveAvailable = false
    private(set) var inputAvailable = false
    private(set) var voiceTools = false
    private let onLost: () -> Void
    private var secret: String
    private var paired = false
    private var closed = false
    private var live = false
    private var signal: Signal?
    private var peer: RTCPeerConnection?
    private var control: RTCDataChannel?
    private var pictures: RTCDataChannel?
    private var nextID: UInt32 = 0
    private var pending = [UInt32: Pending]()

    init(secret: String, paired: Bool = false, onLost: @escaping () -> Void) {
        self.paired = paired
        self.secret = secret
        self.onLost = onLost
        super.init()
    }

    func close() {
        closed = true
        secret = ""
        reset()
    }

    private func reset() {
        let notify = !closed && live && paired
        live = false
        skydiveAvailable = false
        inputAvailable = false
        voiceTools = false
        signal?.close()
        signal = nil
        let previous = peer
        peer = nil
        control?.delegate = nil
        pictures?.delegate = nil
        control = nil
        pictures = nil
        previous?.delegate = nil
        previous?.close()
        for id in Array(pending.keys) {
            finish(id, .failure(URLError(.networkConnectionLost)))
        }
        onLiveLost?()
        onLiveLost = nil
        if notify { onLost() }
    }

    private func connect() async throws {
        guard peer == nil, !closed else { throw URLError(.cannotConnectToHost) }
        let channel = try Signal(secret: secret)
        let config = RTCConfiguration()
        config.sdpSemantics = .unifiedPlan
        config.iceServers = [RTCIceServer(urlStrings: ["stun:stun.cloudflare.com:3478"])]
        let constraints = RTCMediaConstraints(mandatoryConstraints: nil, optionalConstraints: nil)
        guard let pc = Self.factory.peerConnection(with: config, constraints: constraints, delegate: self) else {
            channel.close()
            throw URLError(.cannotConnectToHost)
        }
        signal = channel
        peer = pc
        let watchdog = Task { [weak self] in
            try await Task.sleep(nanoseconds: 25_000_000_000)
            if let self, self.peer === pc { self.reset() }
        }
        defer { watchdog.cancel() }
        do {
            try await channel.negotiate(pc)
            while peer === pc {
                try Task.checkCancellation()
                if control?.readyState == .open, pictures?.readyState == .open {
                    live = true
                    channel.close()
                    signal = nil
                    return
                }
                try await Task.sleep(nanoseconds: 40_000_000)
            }
            throw URLError(.networkConnectionLost)
        } catch {
            if peer === pc { reset() }
            throw error
        }
    }

    // Authenticate the exact offer and hint after reconnect. The pairing
    // secret is the lowercase hex string's UTF-8 bytes, not decoded bytes.
    static func signedOffer(_ offer: LiveCall.Offer, pairingKey: String,
                            timestamp: Int = Int(Date().timeIntervalSince1970)) -> [String: String] {
        let ts = String(timestamp)
        let prefix = switch offer.mode {
        case "macHandsFree": "scubadive.live.mac.hands-free.v1"
        case "mac": "scubadive.live.mac.v1"
        default: "scubadive.live.v1"
        }
        let canonical = "\(prefix)\n\(ts)\n\(offer.sdp.utf8.count)\n\(offer.sdp)\(offer.hint)"
        let key = SymmetricKey(data: Data(pairingKey.utf8))
        let tag = HMAC<SHA256>.authenticationCode(for: Data(canonical.utf8), using: key)
        var fields = ["sdp": offer.sdp, "hint": offer.hint, "ts": ts,
                      "mac": tag.map { String(format: "%02x", $0) }.joined()]
        if offer.controlsMac { fields["mode"] = offer.mode }
        return fields
    }

    func request(_ path: String, headers: [String: String], body: Data?) async throws -> (Int, Data) {
        try Task.checkCancellation()
        guard !closed, ["/pair", "/ping", "/live", "/start", "/test-start", "/skydive/mute", "/mute", "/audio", "/frame", "/end", "/disconnect",
                        "/live/review", "/live/preview", "/live/frame", "/live/workspace", "/live/decision", "/live/end",
                        "/skydive/open", "/skydive/stop", "/skydive/input-mac", "/skydive/input-phone"].contains(path),
              (path == "/pair") != paired else { throw URLError(.badURL) }
        if !live && (path == "/pair" || path == "/ping") { try await connect() }
        guard live, let control, control.readyState == .open else { throw URLError(.networkConnectionLost) }
        guard path != "/audio" || (body?.count == 3840 && control.bufferedAmount <= 16000) else {
            throw URLError(.dataLengthExceedsMaximum)
        }
        nextID &+= 1
        let id = nextID
        var message: [String: Any] = ["path": path, "id": id, "key": secret]
        if let code = headers["X-Code"] { message["code"] = code }
        if let turn = headers["X-Turn"] { message["turn"] = UInt64(turn) }
        if let seq = headers["X-Seq"] { message["seq"] = UInt64(seq) }
        if path == "/live" {
            guard let body, body.count <= LiveCall.bodyLimit else { throw URLError(.dataLengthExceedsMaximum) }
            let offer = try JSONDecoder().decode(LiveCall.Offer.self, from: body)
            message["live"] = Self.signedOffer(offer, pairingKey: secret)
        } else if path == "/live/workspace" {
            guard let id = headers["X-Workspace-ID"].flatMap(UUID.init(uuidString:)),
                  let away = headers["X-Workspace-Away"].flatMap(Bool.init) else { throw URLError(.badURL) }
            message["workspaceID"] = id.uuidString
            message["away"] = away
        } else if path == "/live/review", let known = headers["X-Live-Canvas-ID"],
                  let id = UUID(uuidString: known) {
            message["knownCanvasID"] = id.uuidString
        } else if path == "/live/preview" || path == "/live/decision" {
            guard let nonce = headers["X-Live-Nonce"], LiveCall.Review.validNonce(nonce) else {
                throw URLError(.badURL)
            }
            message["nonce"] = nonce
            if path == "/live/decision" {
                guard let value = headers["X-Live-Approved"], let approved = Bool(value) else {
                    throw URLError(.badURL)
                }
                message["approved"] = approved
            }
        } else if let body { message["audio"] = body.base64EncodedString() }
        // Quiet negative PCM samples produce long runs of '/' in base64.
        // Escaping those can double the payload and exceed the host limit.
        let data = try JSONSerialization.data(withJSONObject: message, options: .withoutEscapingSlashes)
        guard data.count <= (path == "/live" ? 25 * 1024 : 6000) else { throw URLError(.dataLengthExceedsMaximum) }
        let seconds: UInt64
        switch path {
        case "/pair": seconds = 65
        case "/ping": seconds = 4
        case "/live": seconds = 28
        case "/live/frame", "/live/workspace", "/live/review", "/live/decision", "/live/end": seconds = 4
        case "/audio", "/mute", "/end", "/disconnect": seconds = 2
        default: seconds = 10
        }
        return try await withTaskCancellationHandler {
            try Task.checkCancellation()
            return try await withCheckedThrowingContinuation { continuation in
                let job = Pending(path, continuation)
                pending[id] = job
                job.timeout = Task { [weak self] in
                    do { try await Task.sleep(nanoseconds: seconds * 1_000_000_000) }
                    catch { return }
                    guard let self, self.pending[id] != nil else { return }
                    self.finish(id, .failure(URLError(.timedOut)))
                    if path == "/ping" { self.reset() }
                }
                if !control.sendData(RTCDataBuffer(data: data, isBinary: false)) { reset() }
            }
        } onCancel: { [weak self] in
            Task { @MainActor in self?.finish(id, .failure(CancellationError())) }
        }
    }

    private func finish(_ id: UInt32, _ result: Result<(Int, Data), Error>) {
        guard let job = pending.removeValue(forKey: id) else { return }
        job.timeout?.cancel()
        job.reply.resume(with: result)
    }

    private func receive(_ data: Data) {
        guard data.count <= 25 * 1024, let reply = try? JSONDecoder().decode(Reply.self, from: data),
              data.count <= 1024 || reply.id.flatMap({ pending[$0]?.path.hasPrefix("/live") }) == true else { return }
        if reply.id == nil, paired, reply.unpaired == true { onUnpair?(); return }
        if reply.id == nil, paired, let screen = reply.screen {
            onScreen?(screen)
            return
        }
        guard let id = reply.id, let job = pending[id], let status = reply.status,
              (200...599).contains(status) else { return }
        if job.path == "/live/review" && status == 200 {
            // Keep the Mac's optional Canvas document alongside its review.
            // LiveCall.Update validates both fields before displaying them.
            finish(id, .success((status, data)))
        } else if job.path == "/live" && status == 200 {
            let encoder = JSONEncoder()
            encoder.outputFormatting = .withoutEscapingSlashes
            guard let answer = reply.live, let data = try? encoder.encode(answer), data.count <= LiveCall.bodyLimit else {
                finish(id, .failure(URLError(.badServerResponse)))
                return
            }
            finish(id, .success((status, data)))
        } else if job.path == "/pair" && status == 200 {
            guard let session = reply.session, Signal.validKey(session.key),
                  let encoded = try? JSONEncoder().encode(session) else {
                finish(id, .failure(URLError(.badServerResponse)))
                return
            }
            secret = session.key
            paired = true
            skydiveAvailable = session.skydive == true
            finish(id, .success((status, encoded)))
        } else {
            if job.path == "/ping", status == 204 {
                skydiveAvailable = reply.skydive == true
                inputAvailable = reply.input == true
                voiceTools = reply.voiceTools == true
            }
            finish(id, .success((status, Data())))
        }
    }

    private func picture(_ data: Data) {
        guard (9...12008).contains(data.count) else { return }
        let id = data.prefix(4).reduce(UInt32(0)) { ($0 << 8) | UInt32($1) }
        let size = data.dropFirst(4).prefix(4).reduce(0) { ($0 << 8) | Int($1) }
        guard let job = pending[id], ["/frame", "/live/preview", "/live/frame"].contains(job.path) else { return }
        guard (1...2097152).contains(size), job.size == nil || job.size == size,
              job.image.count + data.count - 8 <= size else {
            finish(id, .failure(URLError(.badServerResponse)))
            return
        }
        job.size = size
        job.image.append(data.dropFirst(8))
        if job.image.count == size { finish(id, .success((200, job.image))) }
    }
}

// WebRTC delivers callbacks on its signaling thread. Dispatch in order so
// the picture chunks arrive at the main actor in wire order.
extension WebLink: RTCPeerConnectionDelegate, RTCDataChannelDelegate {
    nonisolated func peerConnection(_ pc: RTCPeerConnection, didOpen channel: RTCDataChannel) {
        DispatchQueue.main.async { [weak self] in
            guard let self, self.peer === pc else { return }
            switch channel.label {
            case "control" where self.control == nil: self.control = channel
            case "pictures" where self.pictures == nil: self.pictures = channel
            default: self.reset(); return
            }
            channel.delegate = self
        }
    }

    nonisolated func peerConnection(_ pc: RTCPeerConnection, didChange state: RTCIceConnectionState) {
        guard state == .disconnected || state == .failed || state == .closed else { return }
        DispatchQueue.main.async { [weak self] in
            if let self, self.peer === pc { self.reset() }
        }
    }

    nonisolated func dataChannelDidChangeState(_ channel: RTCDataChannel) {
        DispatchQueue.main.async { [weak self] in
            guard let self, channel === self.control || channel === self.pictures else { return }
            if channel.readyState == .closing || channel.readyState == .closed { self.reset() }
        }
    }

    nonisolated func dataChannel(_ channel: RTCDataChannel, didReceiveMessageWith buffer: RTCDataBuffer) {
        let data = buffer.data
        let binary = buffer.isBinary
        DispatchQueue.main.async { [weak self] in
            guard let self else { return }
            if channel === self.control && !binary { self.receive(data) }
            if channel === self.pictures && binary { self.picture(data) }
        }
    }

    nonisolated func peerConnection(_ pc: RTCPeerConnection, didChange state: RTCSignalingState) {}
    nonisolated func peerConnection(_ pc: RTCPeerConnection, didChange state: RTCIceGatheringState) {}
    nonisolated func peerConnection(_ pc: RTCPeerConnection, didAdd stream: RTCMediaStream) {}
    nonisolated func peerConnection(_ pc: RTCPeerConnection, didRemove stream: RTCMediaStream) {}
    nonisolated func peerConnectionShouldNegotiate(_ pc: RTCPeerConnection) {}
    nonisolated func peerConnection(_ pc: RTCPeerConnection, didGenerate candidate: RTCIceCandidate) {
        DispatchQueue.main.async { [weak self] in
            guard let self, self.peer === pc, !self.live else { return }
            self.signal?.generated(candidate)
        }
    }
    nonisolated func peerConnection(_ pc: RTCPeerConnection, didRemove candidates: [RTCIceCandidate]) {}
}
