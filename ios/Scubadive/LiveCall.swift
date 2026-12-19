import AVFoundation
import Combine
import UIKit
@preconcurrency import WebRTC

private final class LiveRequestPolicy: NSObject, URLSessionTaskDelegate {
    func urlSession(_ session: URLSession, task: URLSessionTask,
                    willPerformHTTPRedirection response: HTTPURLResponse,
                    newRequest request: URLRequest,
                    completionHandler: @escaping (URLRequest?) -> Void) {
        completionHandler(nil)
    }
}

/// The selected host authorizes setup only. Media travels on a separate peer.
/// WebRTC plays the negotiated inbound audio track through its iOS audio device.
@MainActor final class LiveCall: NSObject, ObservableObject {
    enum Phase { case idle, reconnecting, permission, connecting, talking, closing }
    @Published private(set) var phase: Phase = .idle
    @Published private(set) var muted = true
    private var talkAndRead = false

    // Mute the inbound voice only. The mic, Mac video and data channel stay live.
    func setTalkAndRead(_ enabled: Bool) {
        talkAndRead = enabled
        applyReplyAudio()
    }

    private func applyReplyAudio() {
        for receiver in peer?.receivers ?? [] {
            guard let track = receiver.track as? RTCAudioTrack else { continue }
            Self.setReplyAudio(track, audible: !talkAndRead && phase != .closing)
        }
    }

    static func setReplyAudio(_ track: RTCAudioTrack, audible: Bool) {
        track.source.volume = audible ? 1 : 0
        track.isEnabled = audible
    }
    @Published private(set) var notice = ""
    @Published private(set) var camera: RTCVideoTrack?
    @Published private(set) var cameraPending = false
    @Published private(set) var videoAvailable = false
    @Published private(set) var startedAt = Date()

    @Published private(set) var controlsMac = false
    @Published private(set) var handsFree = false
    @Published private(set) var transcript = LiveTranscript()
    @Published private(set) var canvas: PhoneCanvas?
    private var canvasID: UUID?
    @Published private(set) var review: Review?
    @Published private(set) var preview: UIImage?
    @Published private(set) var deciding = false
    @Published private(set) var frame: UIImage?
    struct Workspace: Decodable, Equatable {
        let workspaceID: UUID
        let away: Bool
        let canSwitch: Bool
    }
    @Published private(set) var workspace: Workspace?
    @Published private(set) var switchingScreen = false
    private var pendingWorkspace: Workspace?
    private var frameEpoch = 0

    func switchWorkspace() {
        guard controlsMac, attached != nil, phase == .talking, review == nil, !deciding,
              !switchingScreen, let workspace, workspace.canSwitch else { return }
        guard videoPump?.setSharing(false) == true else { stop(); return }
        switchingScreen = true
        pendingWorkspace = workspace
        frameEpoch += 1
        frame = nil
    }

    private var videoPump: MacVideo?
    private var frameTask: Task<Void, Never>?
    private var earlyStart = false
    private var pendingDecision: (Review, Bool)?
    private var attached: WebLink?
    private var reviewTask: Task<Void, Never>?

    private var peer: RTCPeerConnection?
    private var events: RTCDataChannel?
    private var mic: RTCAudioTrack?
    private var sender: RTCRtpSender?
    private var capturer: RTCCameraVideoCapturer?
    private var attempt = UUID()
    private var opening: Task<Void, Never>?
    private var timer: Task<Void, Never>?
    private var cameraTask: Task<Void, Never>?
    private var iceGrace: Task<Void, Never>?

    func start(session: Session, invite: String?, hint: String, mac: Bool, handsFree: Bool = false) {
        guard phase == .idle, UIApplication.shared.applicationState == .active else { return }
        guard !mac || invite == nil, session.mode == .live, session.canOpenLive, invite != nil || session.canStartMacLive else {
            notice = "Mute the laptop mic and check your connection."
            return
        }
        guard invite.map({ Self.validInvite($0) }) ?? true, hint.utf8.count <= 300 else {
            notice = "Check your preview invite and hint."
            return
        }
        notice = ""
        controlsMac = mac
        self.handsFree = mac && handsFree
        phase = invite == nil && !session.canRequestLive ? .reconnecting : .permission
        let id = UUID()
        attempt = id
        opening = Task {
            if invite == nil {
                do { try await session.prepareMacLive() }
                catch {
                    if attempt == id { finish("Couldn’t reconnect. Unlock your Mac and open Scubadive.") }
                    return
                }
            }
            guard attempt == id else { return }
            guard UIApplication.shared.applicationState == .active else { finish(); return }
            phase = .permission
            let allowed = await AVAudioApplication.requestRecordPermission()
            guard attempt == id else { return }
            guard allowed else { finish("Allow microphone access in Settings to use Live."); return }
            // The permission alert may leave the scene briefly inactive.
            for _ in 0..<20 where UIApplication.shared.applicationState != .active {
                try? await Task.sleep(for: .milliseconds(100))
                guard attempt == id else { return }
            }
            guard UIApplication.shared.applicationState == .active else { finish(); return }
            phase = .connecting
            timer = Task {
                do { try await Task.sleep(for: .seconds(45)) } catch { return }
                if attempt == id && phase == .connecting { finish("Connection timed out.") }
            }
            do {
                try await negotiate(session: session, invite: invite, hint: hint)
            } catch {
                guard attempt == id else { return }
                finish((error as? LiveFailure)?.message ?? "Couldn’t connect to Live. Check your network and try again.")
            }
        }
    }

    private func negotiate(session: Session, invite: String?, hint: String) async throws {
        let config = RTCConfiguration()
        config.sdpSemantics = .unifiedPlan
        let constraints = RTCMediaConstraints(mandatoryConstraints: nil, optionalConstraints: nil)
        let factory = WebLink.factory
        guard let pc = factory.peerConnection(with: config, constraints: constraints, delegate: self)
        else { throw URLError(.cannotConnectToHost) }
        peer = pc
        let audio = factory.audioTrack(with: factory.audioSource(with: constraints), trackId: "voice")
        audio.isEnabled = false
        mic = audio
        guard pc.add(audio, streamIds: ["live"]) != nil else { throw URLError(.cannotConnectToHost) }
        let video = RTCRtpTransceiverInit()
        video.direction = .sendOnly
        sender = pc.addTransceiver(of: .video, init: video)?.sender
        if controlsMac && sender == nil { throw LiveFailure(message: "Mac video is unavailable.") }
        guard let channel = pc.dataChannel(forLabel: "oai-events", configuration: RTCDataChannelConfiguration())
        else { throw URLError(.cannotConnectToHost) }
        events = channel
        channel.delegate = self

        let offer: RTCSessionDescription = try await withCheckedThrowingContinuation { reply in
            pc.offer(for: constraints) { description, error in
                if let description { reply.resume(returning: description) }
                else { reply.resume(throwing: error ?? URLError(.badServerResponse)) }
            }
        }
        try Task.checkCancellation()
        try await withCheckedThrowingContinuation { (reply: CheckedContinuation<Void, Error>) in
            pc.setLocalDescription(offer) { error in
                if let error { reply.resume(throwing: error) } else { reply.resume() }
            }
        }
        for _ in 0..<200 {
            if pc.iceGatheringState == .complete { break }
            try await Task.sleep(for: .milliseconds(50))
        }
        try Task.checkCancellation()
        guard peer === pc, pc.iceGatheringState == .complete, let local = pc.localDescription else {
            throw URLError(.timedOut)
        }
        guard UIApplication.shared.applicationState == .active, session.canOpenLive else {
            throw URLError(.cancelled)
        }
        let body = try Self.offerBody(local.sdp, hint: hint, mac: controlsMac, handsFree: handsFree)
        let sdp: String
        if let invite {
            sdp = try await hostedExchange(body, invite: invite)
        } else {
            do {
                let (status, data) = try await session.requestLive(body)
                try Task.checkCancellation()
                guard peer === pc else { throw CancellationError() }
                if status == 200 && controlsMac {
                    guard let link = session.liveLink else { throw URLError(.networkConnectionLost) }
                    attached = link
                    link.onLiveLost = { [weak self] in self?.finish("Mac disconnected. Live stopped.") }
                }
                if handsFree && status == 403 {
                    throw LiveFailure(message: "Open Phone in Scubadive on your unlocked Mac. Allow Live and Hands-free for this phone, or choose Ask every time here.")
                }
                sdp = try Self.answer(data, status: status, hosted: false, mac: controlsMac)
            } catch let failure as LiveFailure {
                throw failure
            } catch {
                throw LiveFailure(message: "Check your connection and open Scubadive on your unlocked Mac.")
            }
        }
        try Task.checkCancellation()
        guard peer === pc else { throw CancellationError() }
        let answer = RTCSessionDescription(type: .answer, sdp: sdp)
        try await withCheckedThrowingContinuation { (reply: CheckedContinuation<Void, Error>) in
            pc.setRemoteDescription(answer) { error in
                if let error { reply.resume(throwing: error) } else { reply.resume() }
            }
        }
        try Task.checkCancellation()
        guard peer === pc else { throw CancellationError() }
        applyReplyAudio()
        if controlsMac {
            guard let sender, Self.acceptsCamera(sdp) else {
                throw LiveFailure(message: "Live couldn’t accept Mac screen video. The call stopped.")
            }
            videoPump = MacVideo(sender: sender)
            if earlyStart { beginTalking() }
        } else {
            videoAvailable = sender != nil && Self.acceptsCamera(sdp)
        }
    }

    // The local offer has a single send-only video transceiver. Check the
    // accepted answer, keeping audio and data-channel attributes out of video.
    static func acceptsCamera(_ sdp: String) -> Bool {
        var inMedia = false
        var inVideo = false
        var receives = false
        var h264 = false
        for line in sdp.lowercased().split(whereSeparator: { $0.isNewline }) {
            if line.hasPrefix("m=") {
                if inVideo { break }
                inMedia = true
                let fields = line.split(separator: " ")
                guard fields.first == "m=video" else { continue }
                guard fields.count >= 4, let port = UInt16(fields[1]), port > 0 else { return false }
                inVideo = true
            } else if !inMedia || inVideo {
                switch line {
                case "a=recvonly": receives = true
                case "a=inactive", "a=sendonly", "a=sendrecv": receives = false
                default:
                    if inVideo && line.hasPrefix("a=rtpmap:") && line.hasSuffix(" h264/90000") {
                        h264 = true
                    }
                }
            }
        }
        return receives && h264
    }

    private struct LiveFailure: LocalizedError {
        let message: String
        var errorDescription: String? { message }
    }
    struct Offer: Codable {
        let sdp: String
        let hint: String
        var mode: String? = nil
        var controlsMac: Bool { mode == "mac" || mode == "macHandsFree" }
    }
    struct Answer: Codable { let sdp: String }
    static let bodyLimit = 24 * 1024

    static func validInvite(_ text: String) -> Bool {
        Invitation.hex(text, count: 64)
    }

    static func offerBody(_ sdp: String, hint: String, mac: Bool = false, handsFree: Bool = false) throws -> Data {
        guard mac || !handsFree, !sdp.isEmpty, hint.utf8.count <= 300 else { throw URLError(.badURL) }
        let encoder = JSONEncoder()
        encoder.outputFormatting = .withoutEscapingSlashes
        let data = try encoder.encode(Offer(sdp: sdp, hint: hint, mode: mac ? (handsFree ? "macHandsFree" : "mac") : nil))
        guard data.count <= bodyLimit else { throw URLError(.dataLengthExceedsMaximum) }
        return data
    }

    static func hostedRequest(_ body: Data, invite: String) throws -> URLRequest {
        guard validInvite(invite), body.count <= bodyLimit else { throw URLError(.badURL) }
        var request = URLRequest(url: URL(string: "https://scubadive.dev/api/live")!, timeoutInterval: 28)
        request.httpMethod = "POST"
        request.setValue("Bearer " + invite, forHTTPHeaderField: "Authorization")
        request.setValue("application/json", forHTTPHeaderField: "Content-Type")
        request.httpBody = body
        return request
    }

    private func hostedExchange(_ body: Data, invite: String) async throws -> String {
        let request = try Self.hostedRequest(body, invite: invite)
        let config = URLSessionConfiguration.ephemeral
        config.urlCache = nil
        config.httpCookieStorage = nil
        config.urlCredentialStorage = nil
        config.timeoutIntervalForResource = 28
        let session = URLSession(configuration: config, delegate: LiveRequestPolicy(), delegateQueue: nil)
        defer { session.invalidateAndCancel() }
        let (data, reply) = try await session.data(for: request)
        return try Self.answer(data, status: (reply as? HTTPURLResponse)?.statusCode ?? 0, hosted: true)
    }

    static func answer(_ data: Data, status: Int, hosted: Bool, mac: Bool = false) throws -> String {
        switch status {
        case 200:
            guard data.count <= bodyLimit,
                  let reply = try? JSONDecoder().decode(Answer.self, from: data),
                  !reply.sdp.isEmpty else { throw URLError(.badServerResponse) }
            return reply.sdp
        case 401, 403, 409, 410:
            if mac {
                throw LiveFailure(message: "Unlock your Mac, save your API key and allow Live from a trusted phone in Scubadive Settings → Live. Allow screen recording and control access.")
            }
            throw LiveFailure(message: hosted
                ? "Check your invite. Each preview invite expires and works only once."
                : "In Scubadive Settings → Live on your Mac, open Phone camera calls and allow one call.")
        case 429: throw LiveFailure(message: "The call limit was reached. Check with your host.")
        default:
            throw LiveFailure(message: hosted
                ? "Hosted preview is unavailable. Check with your invite provider."
                : "Update Scubadive on your Mac and check iPhone Live access in Settings.")
        }
    }

    private struct Event: Decodable {
        struct Delegation: Decodable { let id: String }
        struct Nested: Decodable {
            let type: String
            let item: Message?
        }
        // Only assistant messages can supply missing captions. Function
        // arguments, tool results and reasoning never become reply text.
        struct Message: Decodable {
            struct Part: Decodable { let type: String; let text: String? }
            let type: String
            let role, status, phase: String?
            let content: [Part]?

            var finalText: String? {
                guard type == "message", role == "assistant", status == nil || status == "completed",
                      phase == nil || phase == "final_answer", let content else { return nil }
                let text = content.compactMap { $0.type == "output_text" ? $0.text : nil }.joined()
                return text.isEmpty || text.utf8.count > 8192 ? nil : text
            }
        }
        let delegation: Delegation?
        let delegation_id: String?
        let type: String
        let reason: String?
        let event: Nested?
        let delta: String?
        let event_id: String?
        let start_ms, end_ms: Int?
    }

    private static let delegationNotice = "The assistant couldn’t finish that request. You can try again."

    func receive(_ data: Data) {
        guard let message = try? JSONDecoder().decode(Event.self, from: data) else { return }
        switch message.type {
        case "session.started" where phase == .connecting:
            if controlsMac && videoPump == nil { earlyStart = true }
            else { beginTalking() }
        case "session.input_transcript.delta", "session.output_transcript.delta":
            guard phase == .talking, let text = message.delta else { return }
            transcript.append(user: message.type == "session.input_transcript.delta",
                              text: text, id: message.event_id, start: message.start_ms, end: message.end_ms)
        case "session.delegation.created" where phase == .talking:
            transcript.beginDelegation(message.delegation?.id ?? message.delegation_id)
        case "response.event":
            switch message.event?.type {
            case "response.created" where phase == .talking:
                transcript.beginDelegation(message.delegation_id)
            case "response.output_item.done" where phase == .talking:
                if let text = message.event?.item?.finalText {
                    transcript.acceptReply(text, delegation: message.delegation_id)
                }
            case "response.failed", "response.incomplete", "response.cancelled":
                if phase == .talking && !transcript.cancelDelegation(message.delegation_id) { return }
                notice = Self.delegationNotice
            case "response.completed" where notice == Self.delegationNotice:
                notice = ""
            default: break
            }
        case "session.closed": finish(message.reason == "expired" ? "OpenAI’s session expired. Start a new call to continue." : "Call ended.")
        case "error": finish("Live reported an error. The call has stopped.")
        default: break
        }
    }

    #if DEBUG && targetEnvironment(simulator)
    // Exercise the real event decoder without connecting or opening the mic.
    func simulateTalking() {
        precondition(phase == .idle && peer == nil)
        phase = .talking
    }
    #endif

    private func beginTalking() {
        guard phase == .connecting else { return }
        timer?.cancel()
        guard UIApplication.shared.applicationState == .active else { finish(); return }
        phase = .talking
        applyReplyAudio()
        startedAt = Date()
        let audio = AVAudioSession.sharedInstance()
        if audio.currentRoute.outputs.contains(where: { $0.portType == .builtInReceiver }) {
            try? audio.overrideOutputAudioPort(.speaker)
        }
        muted = false
        mic?.isEnabled = true
        if let attached, let videoPump {
            streamFrames(attached, videoPump)
            poll(attached)
        }
        // The Mac owns the timer for paired control. Standalone calls
        // use an invite or a one-call camera authorization.
        timer = nil
        guard !controlsMac else { return }
        let id = attempt
        timer = Task {
            do { try await Task.sleep(for: .seconds(600)) } catch { return }
            guard attempt == id, phase == .talking else { return }
            stop()
        }
    }

    private func streamFrames(_ link: WebLink, _ video: MacVideo) {
        frameTask = Task {
            do {
                while attached === link, phase == .talking {
                    let started = ContinuousClock.now
                    let epoch = frameEpoch
                    let (status, data) = try await link.request("/live/frame", headers: [:], body: nil)
                    try Task.checkCancellation()
                    if status == 204 || (status == 200 && (switchingScreen || epoch != frameEpoch || workspace?.away == true)) {
                        frame = nil
                        try await Task.sleep(for: .milliseconds(500))
                        continue
                    }
                    guard UIApplication.shared.applicationState == .active, status == 200,
                          let image = video.push(data) else { throw URLError(.badServerResponse) }
                    frame = image
                    try await Task.sleep(until: started + .milliseconds(500), clock: .continuous)
                }
            } catch {
                if !Task.isCancelled, attached === link {
                    finish("Mac video stopped. Check screen recording access and your connection.")
                }
            }
        }
    }

    struct Review: Codable, Equatable {
        let nonce: String
        let text: String
        let preview: Bool
        var approve: String?

        var actionLabel: String {
            switch approve {
            case "Open browser", "Open app", "Insert text", "Visit once": return approve ?? "Allow once"
            default: return "Allow once"
            }
        }

        static func validNonce(_ nonce: String) -> Bool {
            (16...128).contains(nonce.utf8.count) && nonce.utf8.allSatisfy {
                (65...90).contains($0) || (97...122).contains($0) || (48...57).contains($0) || $0 == 45 || $0 == 95
            }
        }

        var valid: Bool { Self.validNonce(nonce) && (1...8192).contains(text.utf8.count) }
        func canApprove(hasPreview: Bool) -> Bool { valid && (!preview || hasPreview) }
    }

    struct Update: Decodable {
        let workspace: Workspace?
        let review: Review?
        let canvas: PhoneCanvas?
        let canvasID: UUID?
        let canvasCleared: Bool

        private enum CodingKeys: CodingKey { case review, canvas, canvasID, canvasCleared }

        init(from decoder: Decoder) throws {
            workspace = try? Workspace(from: decoder)
            let fields = try decoder.container(keyedBy: CodingKeys.self)
            review = try fields.decodeIfPresent(Review.self, forKey: .review)
            guard review?.valid != false else { throw URLError(.badServerResponse) }
            // Optional presentation data must never block or approve a request.
            canvasID = try? fields.decode(UUID.self, forKey: .canvasID)
            let page = try? fields.decode(PhoneCanvas.self, forKey: .canvas)
            canvas = canvasID != nil && page?.valid == true ? page : nil
            // Missing data can mean the page is unchanged or a review took
            // priority. Only a separate, explicit clear removes it.
            canvasCleared = !fields.contains(.canvas) && !fields.contains(.canvasID)
                && (try? fields.decode(Bool.self, forKey: .canvasCleared)) == true
        }
    }

    private func poll(_ link: WebLink) {
        reviewTask = Task {
            do {
                while attached === link, phase == .talking {
                    if let current = pendingWorkspace {
                        pendingWorkspace = nil
                        let headers = ["X-Workspace-ID": current.workspaceID.uuidString, "X-Workspace-Away": String(!current.away)]
                        let (status, _) = try await link.request("/live/workspace", headers: headers, body: nil)
                        try Task.checkCancellation()
                        guard status == 204 || status == 409 else { throw URLError(.badServerResponse) }
                    }
                    if let (request, allow) = pendingDecision {
                        pendingDecision = nil
                        guard request == review else { throw URLError(.cancelled) }
                        let headers = ["X-Live-Nonce": request.nonce, "X-Live-Approved": String(allow)]
                        let (status, _) = try await link.request("/live/decision", headers: headers, body: nil)
                        try Task.checkCancellation()
                        // The Mac may have handled or expired this prompt while it was on screen.
                        guard status == 204 || status == 409 else { throw URLError(.badServerResponse) }
                        deciding = false
                        review = nil
                        preview = nil
                    }
                    let headers = canvasID.map { ["X-Live-Canvas-ID": $0.uuidString] } ?? [:]
                    let (status, bytes) = try await link.request("/live/review", headers: headers, body: nil)
                    try Task.checkCancellation()
                    guard status == 200 else { throw URLError(.badServerResponse) }
                    let update = try JSONDecoder().decode(Update.self, from: bytes)
                    if pendingWorkspace == nil {
                        if workspace?.workspaceID != update.workspace?.workspaceID {
                            frameEpoch += 1
                            frame = nil
                        }
                        if switchingScreen || workspace?.away != update.workspace?.away {
                            guard let route = update.workspace, videoPump?.setSharing(!route.away) == true else {
                                throw URLError(.badServerResponse)
                            }
                        }
                        workspace = update.workspace
                        switchingScreen = false
                    }
                    if update.canvasCleared {
                        canvasID = nil
                        canvas = nil
                    } else if let page = update.canvas, let id = update.canvasID, id != canvasID {
                        canvasID = id
                        canvas = page
                    }
                    let next = update.review
                    if review != next {
                        pendingDecision = nil
                        deciding = false
                        preview = nil
                        review = next
                        if let next, next.preview {
                            let (code, image) = try await link.request("/live/preview",
                                headers: ["X-Live-Nonce": next.nonce], body: nil)
                            try Task.checkCancellation()
                            if code == 409 { review = nil; continue }
                            guard code == 200, image.count <= 2_097_152,
                                  let snapshot = UIImage(data: image),
                                  snapshot.size.width * snapshot.size.height <= 9_000_000 else {
                                throw URLError(.badServerResponse)
                            }
                            preview = snapshot
                        }
                    }
                    for _ in 0..<5 where pendingDecision == nil && pendingWorkspace == nil {
                        try await Task.sleep(for: .milliseconds(100))
                    }
                }
            } catch {
                if !Task.isCancelled, attached === link { finish("Mac review ended. Live stopped.") }
            }
        }
    }

    func decide(_ request: Review, allow: Bool) {
        guard attached != nil, phase == .talking, !deciding, review == request,
              UIApplication.shared.applicationState == .active,
              !allow || request.canApprove(hasPreview: preview != nil) else { return }
        // A decision and review poll share one serialized command lane.
        deciding = true
        pendingDecision = (request, allow)
    }

    private func detach() {
        transcript = LiveTranscript()
        canvas = nil
        canvasID = nil
        workspace = nil
        pendingWorkspace = nil
        switchingScreen = false
        frameEpoch += 1
        earlyStart = false
        pendingDecision = nil
        frameTask?.cancel()
        frameTask = nil
        videoPump?.stop()
        videoPump = nil
        frame = nil
        reviewTask?.cancel()
        reviewTask = nil
        review = nil
        preview = nil
        deciding = false
        if let link = attached {
            attached = nil
            link.onLiveLost = nil
            Task { _ = try? await link.request("/live/end", headers: [:], body: nil) }
        }
    }

    func toggleMute() {
        guard phase == .talking, !muted || UIApplication.shared.applicationState == .active else { return }
        muted.toggle()
        mic?.isEnabled = !muted
    }

    func stop(immediate: Bool = false) {
        guard phase != .idle else { return }
        detach()
        mic?.isEnabled = false
        muted = true
        stopCamera()
        if phase == .talking, let events, events.readyState == .open {
            let packet = RTCDataBuffer(data: Data(#"{"type":"session.close"}"#.utf8), isBinary: false)
            if events.sendData(packet), !immediate {
                phase = .closing
                applyReplyAudio()
                timer?.cancel()
                timer = Task {
                    do { try await Task.sleep(for: .seconds(15)) } catch { return }
                    finish("Call stopped. Final usage wasn’t confirmed.")
                }
                return
            }
        }
        finish(phase == .permission || phase == .reconnecting ? "" : "Call stopped. Final usage wasn’t confirmed.")
    }

    private func finish(_ message: String = "") {
        detach()
        controlsMac = false
        handsFree = false
        attempt = UUID()
        timer?.cancel()
        opening?.cancel()
        opening = nil
        timer = nil
        iceGrace?.cancel()
        iceGrace = nil
        mic?.isEnabled = false
        mic = nil
        muted = true
        stopCamera()
        videoAvailable = false
        sender = nil
        events?.delegate = nil
        events?.close()
        events = nil
        peer?.delegate = nil
        peer?.close()
        peer = nil
        phase = .idle
        notice = message
    }

    func stopCamera() {
        cameraTask?.cancel()
        cameraTask = nil
        cameraPending = false
        camera?.isEnabled = false
        sender?.track = nil
        capturer?.stopCapture()
        capturer = nil
        camera = nil
    }

    func toggleCamera() {
        if camera != nil || cameraPending { stopCamera(); return }
        guard videoAvailable, phase == .talking else { return }
        notice = ""
        cameraPending = true
        cameraTask = Task {
            let allowed = await AVCaptureDevice.requestAccess(for: .video)
            for _ in 0..<20 where UIApplication.shared.applicationState != .active {
                try? await Task.sleep(for: .milliseconds(100))
                guard !Task.isCancelled else { return }
            }
            guard !Task.isCancelled, phase == .talking else { return }
            guard allowed, UIApplication.shared.applicationState == .active,
                  let device = RTCCameraVideoCapturer.captureDevices().first(where: { $0.position == .back }),
                  let format = RTCCameraVideoCapturer.supportedFormats(for: device)
                    .filter({ $0.videoSupportedFrameRateRanges.contains { $0.minFrameRate <= 15 && $0.maxFrameRate >= 15 } })
                    .min(by: { abs(CMVideoFormatDescriptionGetDimensions($0.formatDescription).width - 960)
                        < abs(CMVideoFormatDescriptionGetDimensions($1.formatDescription).width - 960) })
            else {
                cameraPending = false
                notice = "Check camera access in Settings and try again."
                return
            }
            let source = WebLink.factory.videoSource()
            let track = WebLink.factory.videoTrack(with: source, trackId: "camera")
            let capture = RTCCameraVideoCapturer(delegate: source)
            capturer = capture
            do {
                try await capture.startCapture(with: device, format: format, fps: 15)
                guard capturer === capture, !Task.isCancelled else { return }
                guard UIApplication.shared.applicationState == .active else { stopCamera(); return }
                sender?.track = track
                guard sender?.track != nil else {
                    stopCamera()
                    notice = "Camera unavailable. Voice is still connected."
                    return
                }
                cameraPending = false
                camera = track
            } catch {
                guard capturer === capture else { return }
                stopCamera()
                notice = "Camera unavailable. Voice is still connected."
            }
        }
    }
}

extension LiveCall: RTCPeerConnectionDelegate, RTCDataChannelDelegate {
    nonisolated func dataChannel(_ channel: RTCDataChannel, didReceiveMessageWith buffer: RTCDataBuffer) {
        let data = buffer.data
        DispatchQueue.main.async { [weak self] in
            guard let self, self.events === channel else { return }
            self.receive(data)
        }
    }

    nonisolated func dataChannelDidChangeState(_ channel: RTCDataChannel) {
        DispatchQueue.main.async { [weak self] in
            guard let self, self.events === channel, channel.readyState == .closed else { return }
            self.finish("Disconnected. Final usage wasn’t confirmed.")
        }
    }

    nonisolated func peerConnection(_ pc: RTCPeerConnection, didChange state: RTCIceConnectionState) {
        DispatchQueue.main.async { [weak self] in
            guard let self, self.peer === pc else { return }
            switch state {
            case .disconnected:
                guard self.iceGrace == nil else { return }
                self.iceGrace = Task { @MainActor in
                    do { try await Task.sleep(for: .seconds(4)) } catch { return }
                    guard self.peer === pc else { return }
                    self.iceGrace = nil
                    if pc.iceConnectionState != .connected && pc.iceConnectionState != .completed {
                        self.finish("Connection lost. Final usage wasn’t confirmed.")
                    }
                }
            case .connected, .completed:
                self.iceGrace?.cancel()
                self.iceGrace = nil
            case .failed, .closed:
                self.finish("Connection lost. Final usage wasn’t confirmed.")
            default: break
            }
        }
    }

    nonisolated func peerConnection(_ pc: RTCPeerConnection, didOpen channel: RTCDataChannel) {}
    nonisolated func peerConnection(_ pc: RTCPeerConnection, didChange state: RTCSignalingState) {}
    nonisolated func peerConnection(_ pc: RTCPeerConnection, didChange state: RTCIceGatheringState) {}
    nonisolated func peerConnection(_ pc: RTCPeerConnection, didAdd stream: RTCMediaStream) {
        Task { @MainActor [weak self] in
            if self?.peer === pc { self?.applyReplyAudio() }
        }
    }
    nonisolated func peerConnection(_ pc: RTCPeerConnection, didAdd rtpReceiver: RTCRtpReceiver, streams: [RTCMediaStream]) {
        Task { @MainActor [weak self] in
            if self?.peer === pc { self?.applyReplyAudio() }
        }
    }
    nonisolated func peerConnection(_ pc: RTCPeerConnection, didRemove stream: RTCMediaStream) {}
    nonisolated func peerConnectionShouldNegotiate(_ pc: RTCPeerConnection) {}
    nonisolated func peerConnection(_ pc: RTCPeerConnection, didGenerate candidate: RTCIceCandidate) {}
    nonisolated func peerConnection(_ pc: RTCPeerConnection, didRemove candidates: [RTCIceCandidate]) {}
}
