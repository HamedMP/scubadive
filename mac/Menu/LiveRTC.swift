import AppKit
import AVFoundation
import ScreenCaptureKit
@preconcurrency import WebRTC

private final class RTCRequestPolicy: NSObject, URLSessionTaskDelegate {
    func urlSession(_ session: URLSession, task: URLSessionTask,
                    willPerformHTTPRedirection response: HTTPURLResponse,
                    newRequest request: URLRequest,
                    completionHandler: @escaping (URLRequest?) -> Void) {
        completionHandler(nil)
    }
}

/// ScreenCaptureKit delivers NV12 buffers directly to the WebRTC video source.
/// Keep conversion off the menu's main thread. The lock fences queued frames
/// against shutdown, including when a stream is still starting.
private final class LiveDisplay: NSObject, SCStreamOutput, SCStreamDelegate {
    let queue = DispatchQueue(label: "dev.scubadive.live.display", qos: .userInitiated)
    let source: RTCVideoSource
    private let capturer: RTCVideoCapturer
    private let display: CGDirectDisplayID
    private let failed: () -> Void
    private let lock = NSLock()
    private var running = true

    init(display: CGDirectDisplayID, source: RTCVideoSource, failed: @escaping () -> Void) {
        self.display = display
        self.source = source
        self.capturer = RTCVideoCapturer(delegate: source)
        self.failed = failed
    }

    func stop() {
        lock.lock()
        running = false
        lock.unlock()
    }

    func stream(_ stream: SCStream, didStopWithError error: Error) {
        stop()
        failed()
    }

    func stream(_ stream: SCStream, didOutputSampleBuffer sample: CMSampleBuffer,
                of type: SCStreamOutputType) {
        guard type == .screen, sample.isValid,
              let info = CMSampleBufferGetSampleAttachmentsArray(sample, createIfNecessary: false)
                as? [[SCStreamFrameInfo: Any]],
              let status = info.first?[.status] as? Int,
              SCFrameStatus(rawValue: status) == .complete,
              let pixels = sample.imageBuffer else { return }
        guard CGMainDisplayID() == display, CGDisplayIsActive(display) != 0,
              CGDisplayIsAsleep(display) == 0, CGPreflightScreenCaptureAccess(),
              let user = CGSessionCopyCurrentDictionary() as? [String: Any],
              user[kCGSessionOnConsoleKey] as? Bool == true,
              user["CGSSessionScreenIsLocked"] as? Bool != true else {
            stop()
            failed()
            return
        }
        let frame = RTCVideoFrame(buffer: RTCCVPixelBuffer(pixelBuffer: pixels), rotation: ._0,
                                  timeStampNs: Int64(DispatchTime.now().uptimeNanoseconds))
        lock.lock()
        defer { lock.unlock() }
        if running { source.capturer(capturer, didCapture: frame) }
    }
}

@MainActor final class LiveRTC: NSObject {
    private struct Failure: LocalizedError {
        let reason: String
        init(_ reason: String) { self.reason = reason }
        var errorDescription: String? { reason }
    }

    private static let factory: RTCPeerConnectionFactory = {
        RTCInitializeSSL()
        let encoder = RTCDefaultVideoEncoderFactory()
        if let h264 = RTCDefaultVideoEncoderFactory.supportedCodecs().first(where: { $0.name == "H264" }) {
            encoder.preferredCodec = h264
        }
        return RTCPeerConnectionFactory(encoderFactory: encoder, decoderFactory: RTCDefaultVideoDecoderFactory())
    }()

    private var peer: RTCPeerConnection?
    private var events: RTCDataChannel?
    private var network: URLSession?
    private var audioSender: RTCRtpSender?
    private var videoSender: RTCRtpSender?
    private var mic: RTCAudioTrack?
    private var video: RTCVideoTrack?
    private var display: LiveDisplay?
    private var stream: SCStream?
    private var startStream: Task<Void, Never>?
    private var primary: CGDirectDisplayID = 0
    private var messageLimit = 65_536
    var jpegLimit: Int { min(150 * 1024, (messageLimit - 2048) / 4 * 3) }
    private var started = false
    private var ending = false
    private var iceGrace: Task<Void, Never>?
    private var muted = false
    private var onEvent: (@MainActor ([String: Any]) -> Void)?
    private var onFailure: (@MainActor (String) -> Void)?

    func connect(key: String, session: [String: Any],
                 onEvent: @escaping @MainActor ([String: Any]) -> Void,
                 onFailure: @escaping @MainActor (String) -> Void) async throws {
        guard peer == nil else { throw Failure("A Live connection is already open.") }
        guard CGPreflightScreenCaptureAccess(), AVCaptureDevice.authorizationStatus(for: .audio) == .authorized
        else { throw Failure("Allow microphone and screen recording access for Scubadive.") }
        primary = CGMainDisplayID()
        let config = RTCConfiguration()
        config.sdpSemantics = .unifiedPlan
        let constraints = RTCMediaConstraints(mandatoryConstraints: nil, optionalConstraints: nil)
        guard let pc = Self.factory.peerConnection(with: config, constraints: constraints, delegate: self)
        else { throw Failure("Couldn’t create a WebRTC connection.") }
        peer = pc
        self.onEvent = onEvent
        self.onFailure = onFailure
        do {
            // Reserve media directions without opening the microphone or
            // capturing the screen. The native audio device plays the reply.
            let audio = RTCRtpTransceiverInit()
            audio.direction = .sendRecv
            let screen = RTCRtpTransceiverInit()
            screen.direction = .sendOnly
            guard let voice = pc.addTransceiver(of: .audio, init: audio),
                  let visual = pc.addTransceiver(of: .video, init: screen),
                  let channel = pc.dataChannel(forLabel: "oai-events", configuration: RTCDataChannelConfiguration())
            else { throw Failure("WebRTC can’t negotiate audio and video.") }
            audioSender = voice.sender
            videoSender = visual.sender
            events = channel
            channel.delegate = self
            let offer: RTCSessionDescription = try await withCheckedThrowingContinuation { reply in
                pc.offer(for: constraints) { description, error in
                    if let description { reply.resume(returning: description) }
                    else { reply.resume(throwing: error ?? URLError(.badServerResponse)) }
                }
            }
            try check(pc)
            try await withCheckedThrowingContinuation { (reply: CheckedContinuation<Void, Error>) in
                pc.setLocalDescription(offer) { error in
                    if let error { reply.resume(throwing: error) } else { reply.resume() }
                }
            }
            for _ in 0..<200 {
                try check(pc)
                if pc.iceGatheringState == .complete { break }
                try await Task.sleep(for: .milliseconds(50))
            }
            try check(pc)
            guard pc.iceGatheringState == .complete, let sdp = pc.localDescription?.sdp,
                  sdp.contains("H264/90000") else { throw Failure("Couldn’t prepare a Live video offer.") }
            let answer = try await exchange(key: key, session: session, sdp: sdp)
            messageLimit = try LiveProtocol.messageLimit(answer.sdp)
            try check(pc)
            try await withCheckedThrowingContinuation { (reply: CheckedContinuation<Void, Error>) in
                pc.setRemoteDescription(answer) { error in
                    if let error { reply.resume(throwing: error) } else { reply.resume() }
                }
            }
            try check(pc)
        } catch {
            if peer === pc { close() }
            throw error
        }
    }

    private func check(_ pc: RTCPeerConnection) throws {
        try Task.checkCancellation()
        guard peer === pc, !ending else { throw CancellationError() }
    }

    private func exchange(key: String, session: [String: Any], sdp: String) async throws -> RTCSessionDescription {
        let config = URLSessionConfiguration.ephemeral
        config.urlCache = nil
        config.httpCookieStorage = nil
        config.urlCredentialStorage = nil
        config.timeoutIntervalForResource = 20
        let client = URLSession(configuration: config, delegate: RTCRequestPolicy(), delegateQueue: nil)
        network = client
        defer {
            client.invalidateAndCancel()
            if network === client { network = nil }
        }
        var request = URLRequest(url: URL(string: "https://api.openai.com/v1/live/sessions")!)
        request.httpMethod = "POST"
        request.setValue("Bearer " + key, forHTTPHeaderField: "Authorization")
        request.setValue("application/json", forHTTPHeaderField: "Content-Type")
        var live = session
        if var audio = live["audio"] as? [String: Any] {
            audio.removeValue(forKey: "format")
            live["audio"] = audio
        }
        request.httpBody = try JSONSerialization.data(withJSONObject: [
            "session": live, "transport": ["type": "webrtc", "sdp": sdp]
        ] as [String: Any])
        let (data, response) = try await client.data(for: request)
        switch (response as? HTTPURLResponse)?.statusCode {
        case 200, 201: break
        case 401, 403: throw Failure("Check the API key and GPT-Live project access.")
        case 429: throw Failure("API rate or spending limit reached.")
        default: throw Failure("OpenAI couldn’t start a video session.")
        }
        guard let reply = try JSONSerialization.jsonObject(with: data) as? [String: Any],
              let transport = reply["transport"] as? [String: Any],
              let answer = transport["sdp"] as? String,
              let section = answer.lowercased().components(separatedBy: "m=")
                .first(where: { $0.hasPrefix("video ") }),
              !section.hasPrefix("video 0 "), section.contains("h264/90000"),
              section.contains("a=recvonly") || section.contains("a=sendrecv")
        else { throw Failure("The Live service didn’t accept H.264 screen video.") }
        return RTCSessionDescription(type: .answer, sdp: answer)
    }

    private func startMedia() {
        guard let pc = peer, !started, !ending else { return }
        started = true
        let constraints = RTCMediaConstraints(mandatoryConstraints: nil, optionalConstraints: nil)
        let track = Self.factory.audioTrack(with: Self.factory.audioSource(with: constraints), trackId: "microphone")
        track.isEnabled = !muted
        mic = track
        audioSender?.track = track
        startStream = Task {
            do {
                let content = try await SCShareableContent.excludingDesktopWindows(false, onScreenWindowsOnly: false)
                try check(pc)
                guard CGPreflightScreenCaptureAccess(), CGMainDisplayID() == primary,
                      let screen = content.displays.first(where: { $0.displayID == primary }),
                      screen.width > 0, screen.height > 0 else { throw Failure("Primary display unavailable.") }
                let own = content.applications.filter { $0.processID == getpid() }
                let filter: SCContentFilter
                if own.isEmpty {
                    // A menu-only process can be absent from the returned app
                    // list. Include only known other processes, never new panels.
                    let others = content.applications.filter { $0.processID != getpid() }
                    guard !others.isEmpty else { throw Failure("No shareable apps.") }
                    filter = SCContentFilter(display: screen, including: others, exceptingWindows: [])
                } else {
                    filter = SCContentFilter(display: screen, excludingApplications: own, exceptingWindows: [])
                }
                let config = SCStreamConfiguration()
                let scale = min(1.0, 1440.0 / Double(max(screen.width, screen.height)))
                config.width = max(2, Int(Double(screen.width) * scale) / 2 * 2)
                config.height = max(2, Int(Double(screen.height) * scale) / 2 * 2)
                config.minimumFrameInterval = CMTime(value: 1, timescale: 4)
                config.queueDepth = 3
                config.pixelFormat = kCVPixelFormatType_420YpCbCr8BiPlanarVideoRange
                config.showsCursor = true
                config.capturesAudio = false
                let source = Self.factory.videoSource()
                let output = LiveDisplay(display: primary, source: source) { [weak self = self, weak pc = pc] in
                    DispatchQueue.main.async {
                        guard let self, let pc, self.peer === pc, !self.ending else { return }
                        self.fail("Screen sharing was interrupted.")
                    }
                }
                let capture = SCStream(filter: filter, configuration: config, delegate: output)
                try capture.addStreamOutput(output, type: .screen, sampleHandlerQueue: output.queue)
                let track = Self.factory.videoTrack(with: source, trackId: "primary")
                video = track
                videoSender?.track = track
                display = output
                stream = capture
                try await capture.startCapture()
                if peer !== pc || ending { try? await capture.stopCapture() }
            } catch {
                if peer === pc && !ending { fail("Couldn’t share the primary display. Check Screen Recording access.") }
            }
        }
    }

    private func receive(_ data: Data) {
        guard let event = try? JSONSerialization.jsonObject(with: data) as? [String: Any],
              let type = event["type"] as? String else { return }
        if type == "session.started" { startMedia() }
        if type == "session.closed" { stopMedia() }
        onEvent?(event)
    }

    func send(_ event: [String: Any]) -> Bool {
        guard started, !ending, let channel = events, channel.readyState == .open,
              JSONSerialization.isValidJSONObject(event),
              let data = try? JSONSerialization.data(withJSONObject: event, options: .withoutEscapingSlashes),
              data.count <= messageLimit
        else { return false }
        if event["type"] as? String == "session.close" { stopMedia() }
        return channel.sendData(RTCDataBuffer(data: data, isBinary: false))
    }

    func setMuted(_ value: Bool) {
        muted = value
        mic?.isEnabled = !value && !ending
    }

    private func stopMedia() {
        ending = true
        startStream?.cancel()
        startStream = nil
        mic?.isEnabled = false
        video?.isEnabled = false
        display?.stop()
        audioSender?.track = nil
        videoSender?.track = nil
        mic = nil
        video = nil
        display = nil
        if let capture = stream {
            stream = nil
            Task { try? await capture.stopCapture() }
        }
    }

    private func fail(_ reason: String) {
        let notify = onFailure
        close()
        notify?(reason)
    }

    func close() {
        iceGrace?.cancel()
        stopMedia()
        onEvent = nil
        onFailure = nil
        network?.invalidateAndCancel()
        network = nil
        audioSender = nil
        videoSender = nil
        events?.delegate = nil
        events?.close()
        events = nil
        peer?.delegate = nil
        peer?.close()
        peer = nil
        started = false
        ending = false
        muted = false
    }
}

extension LiveRTC: RTCPeerConnectionDelegate, RTCDataChannelDelegate {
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
            self.fail("Live disconnected. Final usage unconfirmed.")
        }
    }

    nonisolated func peerConnection(_ pc: RTCPeerConnection, didChange state: RTCIceConnectionState) {
        Task { @MainActor [weak self] in
            guard let self, self.peer === pc else { return }
            self.iceGrace?.cancel()
            switch pc.iceConnectionState {
            case .disconnected:
                self.iceGrace = Task { @MainActor [weak self = self] in
                    do { try await Task.sleep(for: .seconds(4)) } catch { return }
                    if self?.peer === pc, pc.iceConnectionState == .disconnected {
                        self?.fail("Live connection lost. Final usage unconfirmed.")
                    }
                }
            case .failed, .closed: self.fail("Live connection lost. Final usage unconfirmed.")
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
