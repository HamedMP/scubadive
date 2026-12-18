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
    enum Phase { case idle, permission, connecting, talking, closing }
    @Published private(set) var phase: Phase = .idle
    @Published private(set) var muted = true
    @Published private(set) var notice = ""
    @Published private(set) var camera: RTCVideoTrack?
    @Published private(set) var cameraPending = false
    @Published private(set) var videoAvailable = false
    @Published private(set) var startedAt = Date()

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

    func start(session: Session, invite: String?, hint: String) {
        guard phase == .idle, UIApplication.shared.applicationState == .active else { return }
        guard session.canOpenLive, invite != nil || session.canRequestLive else {
            notice = "Mute the laptop mic and check your connection."
            return
        }
        guard invite.map({ Self.validInvite($0) }) ?? true, hint.utf8.count <= 300 else {
            notice = "Check your preview invite and hint."
            return
        }
        notice = ""
        phase = .permission
        let id = UUID()
        attempt = id
        opening = Task {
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
        let body = try Self.offerBody(local.sdp, hint: hint)
        let sdp: String
        if let invite {
            sdp = try await hostedExchange(body, invite: invite)
        } else {
            do {
                let (status, data) = try await session.requestLive(body)
                sdp = try Self.answer(data, status: status, hosted: false)
            } catch let failure as LiveFailure {
                throw failure
            } catch {
                throw LiveFailure(message: "Check your Mac connection and update the Scubadive menu app. Approve a new call before trying again.")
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
        videoAvailable = sender != nil && Self.acceptsCamera(sdp)
        // The selected host starts the session. Wait for session.started.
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

    private struct LiveFailure: Error { let message: String }
    struct Offer: Codable {
        let sdp: String
        let hint: String
    }
    struct Answer: Codable { let sdp: String }
    static let bodyLimit = 24 * 1024

    static func validInvite(_ text: String) -> Bool {
        Invitation.hex(text, count: 64)
    }

    static func offerBody(_ sdp: String, hint: String) throws -> Data {
        guard !sdp.isEmpty, hint.utf8.count <= 300 else { throw URLError(.badURL) }
        let encoder = JSONEncoder()
        encoder.outputFormatting = .withoutEscapingSlashes
        let data = try encoder.encode(Offer(sdp: sdp, hint: hint))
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

    static func answer(_ data: Data, status: Int, hosted: Bool) throws -> String {
        switch status {
        case 200:
            guard data.count <= bodyLimit,
                  let reply = try? JSONDecoder().decode(Answer.self, from: data),
                  !reply.sdp.isEmpty else { throw URLError(.badServerResponse) }
            return reply.sdp
        case 401, 403, 409, 410:
            throw LiveFailure(message: hosted
                ? "Check your invite. Each preview invite expires and works only once."
                : "Open Live on your Mac and approve one phone call.")
        case 429: throw LiveFailure(message: "The call limit was reached. Check with your host.")
        default:
            throw LiveFailure(message: hosted
                ? "Hosted preview is unavailable. Check with your invite provider."
                : "Update the Scubadive menu app on your Mac and approve a call in Live.")
        }
    }

    private struct Event: Decodable {
        struct Nested: Decodable { let type: String }
        let type: String
        let event: Nested?
    }

    private static let delegationNotice = "The assistant couldn’t finish that request. You can try again."

    func receive(_ data: Data) {
        guard let message = try? JSONDecoder().decode(Event.self, from: data) else { return }
        switch message.type {
        case "session.started" where phase == .connecting:
            timer?.cancel()
            guard UIApplication.shared.applicationState == .active else { finish(); return }
            phase = .talking
            startedAt = Date()
            let audio = AVAudioSession.sharedInstance()
            if audio.currentRoute.outputs.contains(where: { $0.portType == .builtInReceiver }) {
                try? audio.overrideOutputAudioPort(.speaker)
            }
            muted = false
            mic?.isEnabled = true
            timer = Task {
                do { try await Task.sleep(for: .seconds(600)) } catch { return }
                stop()
            }
        case "response.event":
            switch message.event?.type {
            case "response.failed", "response.incomplete", "response.cancelled":
                notice = Self.delegationNotice
            case "response.completed" where notice == Self.delegationNotice:
                notice = ""
            default: break
            }
        case "session.closed": finish("Call ended.")
        case "error": finish("Live reported an error. The call has stopped.")
        default: break
        }
    }

    func toggleMute() {
        guard phase == .talking, !muted || UIApplication.shared.applicationState == .active else { return }
        muted.toggle()
        mic?.isEnabled = !muted
    }

    func stop(immediate: Bool = false) {
        guard phase != .idle else { return }
        mic?.isEnabled = false
        muted = true
        stopCamera()
        if phase == .talking, let events, events.readyState == .open {
            let packet = RTCDataBuffer(data: Data(#"{"type":"session.close"}"#.utf8), isBinary: false)
            if events.sendData(packet), !immediate {
                phase = .closing
                timer?.cancel()
                timer = Task {
                    do { try await Task.sleep(for: .seconds(15)) } catch { return }
                    finish("Call stopped. Final usage wasn’t confirmed.")
                }
                return
            }
        }
        finish(phase == .permission ? "" : "Call stopped. Final usage wasn’t confirmed.")
    }

    private func finish(_ message: String = "") {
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
    nonisolated func peerConnection(_ pc: RTCPeerConnection, didAdd stream: RTCMediaStream) {}
    nonisolated func peerConnection(_ pc: RTCPeerConnection, didRemove stream: RTCMediaStream) {}
    nonisolated func peerConnectionShouldNegotiate(_ pc: RTCPeerConnection) {}
    nonisolated func peerConnection(_ pc: RTCPeerConnection, didGenerate candidate: RTCIceCandidate) {}
    nonisolated func peerConnection(_ pc: RTCPeerConnection, didRemove candidates: [RTCIceCandidate]) {}
}
