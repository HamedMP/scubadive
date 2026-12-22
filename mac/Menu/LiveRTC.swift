import AppKit
import AVFoundation
import CryptoKit
import CoreImage
import CoreVideo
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
    private let copyFrames: Bool
    private let display: CGDirectDisplayID
    private let failed: (String) -> Void
    private let lock = NSLock()
    private var running = true
    private var enabledAfter: UInt64?
    private var discarded = false

    // ScreenCaptureKit can start locally while the network connects. Drop
    // all samples until session.started and attachment, including queued ones.
    func enable() {
        lock.withLock { enabledAfter = CVGetCurrentHostTime() }
    }

    var waitingForChange: Bool { lock.withLock { discarded && submitted == 0 } }
    private var submitted = 0
    private var grid: CaptionSpace?
    private var sampled: ContinuousClock.Instant?

    var captionSpace: CaptionSpace? {
        lock.lock()
        defer { lock.unlock() }
        return running ? grid : nil
    }
    // Keep at most one requested buffer and never pin the stream pool while idle.
    private var lastSubmission: ContinuousClock.Instant?
    private var requestedAfter: UInt64?
    private var requestedPixels: (stamp: UInt64, pixels: CVPixelBuffer)?

    func requestFrame() -> Bool {
        lock.lock()
        defer { lock.unlock() }
        guard running, let lastSubmission, ContinuousClock.now - lastSubmission < .milliseconds(225),
              requestedAfter == nil else { return false }
        requestedAfter = CVGetCurrentHostTime()
        return true
    }

    func requestedFrame() -> CVPixelBuffer? {
        lock.lock()
        defer { lock.unlock() }
        guard let requestedPixels, requestedPixels.stamp <= CVGetCurrentHostTime() else { return nil }
        return requestedPixels.pixels
    }

    func releaseFrame() {
        lock.lock()
        requestedPixels = nil
        requestedAfter = nil
        lock.unlock()
    }

    var frames: Int {
        lock.lock()
        defer { lock.unlock() }
        return submitted
    }

    init(display: CGDirectDisplayID, source: RTCVideoSource, copyFrames: Bool = false, failed: @escaping (String) -> Void) {
        self.display = display
        self.copyFrames = copyFrames
        self.source = source
        self.capturer = RTCVideoCapturer(delegate: source)
        self.failed = failed
    }

    func stop() {
        lock.lock()
        running = false
        requestedPixels = nil
        requestedAfter = nil
        lock.unlock()
    }

    func stream(_ stream: SCStream, didStopWithError error: Error) {
        stop()
        failed("Screen sharing was interrupted.")
    }

    static func canCapture(_ display: CGDirectDisplayID) -> Bool {
        guard CGMainDisplayID() == display, CGDisplayIsActive(display) != 0,
              CGDisplayIsAsleep(display) == 0, CGPreflightScreenCaptureAccess(),
              let user = CGSessionCopyCurrentDictionary() as? [String: Any],
              user[kCGSessionOnConsoleKey] as? Bool == true,
              user["CGSSessionScreenIsLocked"] as? Bool != true else { return false }
        return true
    }

    func stream(_ stream: SCStream, didOutputSampleBuffer sample: CMSampleBuffer,
                of type: SCStreamOutputType) {
        guard type == .screen, sample.isValid,
              let info = CMSampleBufferGetSampleAttachmentsArray(sample, createIfNecessary: false)
                as? [[SCStreamFrameInfo: Any]],
              let status = info.first?[.status] as? Int,
              let state = SCFrameStatus(rawValue: status) else { return }
        // An unchanged desktop can be idle indefinitely. Never resend cached
        // pixels or mistake an idle sample for the first usable image.
        if state == .idle || state == .started { return }
        guard state == .complete, let pixels = sample.imageBuffer,
              Self.canCapture(display) else {
            stop()
            failed("Screen video stopped. Check the primary display and Screen Recording access.")
            return
        }
        let stamp = (info.first?[.displayTime] as? NSNumber)?.uint64Value
        guard lock.withLock({
            guard running, let enabledAfter, stamp.map({ $0 > enabledAfter }) ?? true else {
                discarded = true
                return false
            }
            return true
        }) else { return }
        // Sampling runs on the serial display queue, outside the capture lock.
        let sampleSpace = sampled.map { ContinuousClock.now - $0 >= .milliseconds(500) } ?? true
        let space = sampleSpace ? CaptionSpace(pixels) : nil
        if sampleSpace { sampled = .now }
        // The recovery source owns its pixels, so the encoder cannot pin
        // all the capture pool surfaces. Never replay an old frame.
        let native = RTCCVPixelBuffer(pixelBuffer: pixels)
        let buffer: RTCVideoFrameBuffer = copyFrames ? native.toI420() : native
        let frame = RTCVideoFrame(buffer: buffer, rotation: ._0,
                                  timeStampNs: Int64(DispatchTime.now().uptimeNanoseconds))
        lock.lock()
        defer { lock.unlock() }
        if running {
            source.capturer(capturer, didCapture: frame)
            if sampleSpace { grid = space }
            submitted += 1
            lastSubmission = .now
            // SCK displayTime and mach_absolute_time use the same host ticks.
            // A queued sample delivered after the request may predate the action.
            if let requestedAfter, requestedPixels == nil,
               let stamp, stamp > requestedAfter {
                requestedPixels = (stamp, pixels)
            }
        }
    }
}

@MainActor final class LiveRTC: NSObject {
    private struct Failure: LocalizedError {
        let reason: String
        init(_ reason: String) { self.reason = reason }
        var errorDescription: String? { reason }
    }

    static let instantKey = "live.instantConnect"
    private static let channelID: Int32 = 4
    private static let initializeRTC: Void = {
        // Field trials are process-wide. The bundled framework exposes SPED
        // and SNAP. Don't force a DTLS version the build hasn't advertised.
        if UserDefaults.standard.bool(forKey: instantKey) {
            RTCInitFieldTrialDictionary(["WebRTC-IceHandshakeDtls": "Enabled", "WebRTC-Sctp-Snap": "Enabled"])
        }
        RTCInitializeSSL()
    }()
    private let screenEncoder = LiveScreenEncoderFactory()
    private let builtIn = AudioDevices.useBuiltInMic ? LiveBuiltInAudio() : nil
    private lazy var mediaFactory = Self.makeFactory(builtIn, encoder: screenEncoder)

    private static func makeFactory(_ device: LiveBuiltInAudio?, encoder: LiveScreenEncoderFactory = LiveScreenEncoderFactory()) -> RTCPeerConnectionFactory {
        _ = initializeRTC
        if let h264 = RTCDefaultVideoEncoderFactory.supportedCodecs().first(where: { $0.name == "H264" }) {
            encoder.preferredCodec = h264
        }
        return RTCPeerConnectionFactory(encoderFactory: encoder, decoderFactory: RTCDefaultVideoDecoderFactory(), audioDevice: device)
    }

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
    private var screenWatch: Task<Void, Never>?
    var diagnostic: ((String) -> Void)?
    private var primary: CGDirectDisplayID = 0
    private var messageLimit = 65_536
    var jpegLimit: Int { min(150 * 1024, (messageLimit - 2048) / 4 * 3) }
    private var started = false
    private var ending = false
    private var iceGrace: Task<Void, Never>?
    // Reply volume is independent of the microphone and the system volume.
    var quietReplies = false { didSet { applyOutputPolicy() } }
    private func applyOutputPolicy() {
        for receiver in peer?.receivers ?? [] {
            guard let track = receiver.track as? RTCAudioTrack else { continue }
            track.source.volume = quietReplies ? 0 : 1
            track.isEnabled = !quietReplies && !ending
        }
    }
    private lazy var imageContext = CIContext(options: [.cacheIntermediates: false])

    // LiveDesktop checks the foreground app, display and input revision on
    // both sides of this call. Wait at most one 8 fps interval plus jitter.
    func captionSpace(_ id: CGDirectDisplayID) -> CaptionSpace? {
        guard videoReady, !ending, id == primary else { return nil }
        return display?.captionSpace
    }

    func freshFrame(_ id: CGDirectDisplayID) async throws -> CGImage? {
        try await nextFrame(id, log: true)
    }

    func gameFrame(_ id: CGDirectDisplayID) async throws -> CGImage? {
        try await nextFrame(id, log: false)
    }

    private func nextFrame(_ id: CGDirectDisplayID, log: Bool) async throws -> CGImage? {
        guard videoReady, !ending, id == primary, let output = display,
              output.requestFrame() else { return nil }
        defer { output.releaseFrame() }
        let deadline = ContinuousClock.now.advanced(by: .milliseconds(175))
        while ContinuousClock.now < deadline {
            try Task.checkCancellation()
            guard display === output, !ending else { throw CancellationError() }
            if let pixels = output.requestedFrame() {
                let image = CIImage(cvPixelBuffer: pixels)
                guard let frame = imageContext.createCGImage(image, from: image.extent) else { return nil }
                if log { diagnostic?("Tool image from WebRTC screen stream") }
                return frame
            }
            try await Task.sleep(for: .milliseconds(10))
        }
        if log { diagnostic?("No fresh stream frame · using screen capture") }
        return nil
    }

    private var videoReady = false
    private var muted = false
    private var onEvent: (@MainActor ([String: Any]) -> Void)?
    private var onFailure: (@MainActor (String) -> Void)?

    private var rejectedTicket: (@MainActor () -> Void)?
    private var prepared: Task<RTCSessionDescription, Error>?
    private var configuration: Data?
    private var project: SHA256.Digest?
    private var expiresAt: TimeInterval = 0

    static func standbyLifetime(expiresAt: TimeInterval, now: TimeInterval) -> TimeInterval {
        // Leave time for activation. Never keep an unused peer indefinitely.
        min(5 * 3600, max(0, expiresAt - now - 10))
    }

    func standbyLifetime() async -> TimeInterval {
        guard let task = prepared, (try? await task.value) != nil,
              !Task.isCancelled, prepared != nil, peer != nil else { return 0 }
        return Self.standbyLifetime(expiresAt: expiresAt, now: Date().timeIntervalSince1970)
    }

    // Before Start we only negotiate an offer. No local media tracks, ICE
    // activation or session events until the user actually starts the call.
    func prepare(key: String, session: [String: Any]) {
        guard peer == nil, prepared == nil,
              let data = try? JSONSerialization.data(withJSONObject: session, options: .sortedKeys) else { return }
        configuration = data
        project = SHA256.hash(data: Data(key.utf8))
        prepared = Task { try await self.negotiate(key: key, session: session, instant: true) }
    }

    private func negotiate(key: String, session: [String: Any], instant: Bool) async throws -> RTCSessionDescription {
        try Task.checkCancellation()
        let config = RTCConfiguration()
        config.sdpSemantics = .unifiedPlan
        let constraints = RTCMediaConstraints(mandatoryConstraints: nil, optionalConstraints: nil)
        guard let pc = mediaFactory.peerConnection(with: config, constraints: constraints, delegate: self)
        else { throw Failure("Couldn’t create a WebRTC connection.") }
        peer = pc
        do {
            // Reserve media directions without opening the microphone or
            // capturing the screen. The native audio device plays the reply.
            let audio = RTCRtpTransceiverInit()
            audio.direction = .sendRecv
            let screen = RTCRtpTransceiverInit()
            screen.direction = .sendOnly
            let channelOptions = RTCDataChannelConfiguration()
            if instant {
                channelOptions.isNegotiated = true
                channelOptions.channelId = Self.channelID
            }
            guard let voice = pc.addTransceiver(of: .audio, init: audio),
                  let visual = pc.addTransceiver(of: .video, init: screen),
                  let channel = pc.dataChannel(forLabel: "oai-events", configuration: channelOptions)
            else { throw Failure("WebRTC can’t negotiate audio and video.") }
            audioSender = voice.sender
            applyOutputPolicy()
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
            let answer = try await exchange(key: key, session: session, sdp: sdp, instant: instant)
            try check(pc)
            return answer
        } catch {
            if peer === pc { close() }
            throw error
        }
    }

    func connect(key: String, session: [String: Any],
                 onTicketRejected: @escaping @MainActor () -> Void,
                 onEvent: @escaping @MainActor ([String: Any]) -> Void,
                 onFailure: @escaping @MainActor (String) -> Void) async throws {
        guard CGPreflightScreenCaptureAccess(), muted || AVCaptureDevice.authorizationStatus(for: .audio) == .authorized
        else { throw Failure("Allow microphone and screen recording access for Scubadive.") }
        primary = CGMainDisplayID()
        let inputMuted = muted
        var ticket: RTCSessionDescription?
        if let pending = prepared {
            prepared = nil
            let current = try JSONSerialization.data(withJSONObject: session, options: .sortedKeys)
            let ready = expiresAt > 0
            if configuration == current, project == SHA256.hash(data: Data(key.utf8)),
               let answer = try? await pending.value, peer != nil,
               expiresAt > Date().timeIntervalSince1970 + 5 {
                diagnostic?(ready ? "Instant Connect · ready at Start" : "Instant Connect · completed during Start")
                ticket = answer
            } else {
                diagnostic?("Instant Connect · unavailable, changed or expired")
                pending.cancel()
                close()
                muted = inputMuted
            }
            project = nil
            configuration = nil
        }
        try Task.checkCancellation()
        // A missing ticket can use a standard offer. After applying one,
        // never retry an ambiguous timeout or loss of connectivity.
        let answer: RTCSessionDescription
        if let ticket {
            diagnostic?("Instant Connect · prepared answer · channel 4")
            answer = ticket
            rejectedTicket = onTicketRejected
        } else {
            guard peer == nil else { throw Failure("A Live connection is already open.") }
            diagnostic?("WebRTC · standard connection")
            answer = try await negotiate(key: key, session: session, instant: false)
        }
        guard let pc = peer else { throw CancellationError() }
        self.onEvent = onEvent
        self.onFailure = onFailure
        do {
            messageLimit = try LiveProtocol.messageLimit(answer.sdp)
            try check(pc)
            try await withCheckedThrowingContinuation { (reply: CheckedContinuation<Void, Error>) in
                pc.setRemoteDescription(answer) { error in
                    if let error { reply.resume(throwing: error) } else { reply.resume() }
                }
            }
            try check(pc)
            // Only connect() runs this, never hover/standby. The video sender
            // stays empty until the server confirms the session.
            if !started && startStream == nil { beginCapture(pc, copyFrames: false) }
            diagnostic?("WebRTC · remote answer applied")
            applyOutputPolicy()
        } catch {
            if peer === pc { close() }
            throw error
        }
    }

    private func check(_ pc: RTCPeerConnection) throws {
        try Task.checkCancellation()
        guard peer === pc, !ending else { throw CancellationError() }
    }

    func exchange(key: String, session: [String: Any], sdp: String, instant: Bool) async throws -> RTCSessionDescription {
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
        let endpoint = instant ? "connections" : "sessions"
        var request = URLRequest(url: URL(string: "https://api.openai.com/v1/live/" + endpoint)!)
        if instant { request.timeoutInterval = 6 }
        request.httpMethod = "POST"
        request.setValue("Bearer " + key, forHTTPHeaderField: "Authorization")
        request.setValue("application/json", forHTTPHeaderField: "Content-Type")
        var live = session
        if var audio = live["audio"] as? [String: Any] {
            audio.removeValue(forKey: "format")
            live["audio"] = audio
        }
        var transport: [String: Any] = ["type": "webrtc", "sdp": sdp]
        if instant { transport["dcid"] = Self.channelID }
        request.httpBody = try JSONSerialization.data(withJSONObject: ["session": live, "transport": transport])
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
        if instant {
            guard let expiration = reply["expires_at"] as? TimeInterval, expiration > Date().timeIntervalSince1970 + 5,
                  let id = reply["id"] as? String, !id.isEmpty else { throw Failure("Invalid Live ticket.") }
            expiresAt = expiration
        }
        return RTCSessionDescription(type: .answer, sdp: answer)
    }

    // Counters describe the local encoder and sender, not what the remote
    // service received or understood. Never log SDP, frame contents or IDs.
    private static func counters(_ pc: RTCPeerConnection, sender: RTCRtpSender) async -> (encoded: Int64, sent: Int64, bytes: Int64, packets: Int64) {
        await withCheckedContinuation { reply in
            pc.statistics(for: sender) { report in
                let outbound = report.statistics.values.filter { $0.type == "outbound-rtp" }
                func sum(_ field: String) -> Int64 {
                    outbound.reduce(0) { $0 + (($1.values[field] as? NSNumber)?.int64Value ?? 0) }
                }
                reply.resume(returning: (sum("framesEncoded"), sum("framesSent"), sum("bytesSent"), sum("packetsSent")))
            }
        }
    }

    private func startMedia(_ event: [String: Any]) {
        guard let pc = peer, !started, !ending else { return }
        rejectedTicket = nil
        started = true
        diagnostic?("Video negotiated. Waiting for the first primary display frame.")
        startVideo(pc, initial: event)
    }

    // Audio and the data channel stay connected. A new source on return
    // keeps queued pre-handoff frames out of the resumed stream.
    private var videoGeneration = 0

    func setScreenShared(_ shared: Bool) -> Bool {
        guard let pc = peer, !ending, videoReady else { return false }
        if shared {
            guard startStream == nil, LiveDisplay.canCapture(primary) else { return false }
            startVideo(pc, initial: nil)
        } else {
            stopVideo()
        }
        return true
    }

    private func startVideo(_ pc: RTCPeerConnection, initial event: [String: Any]?,
                            retryDeadline: ContinuousClock.Instant? = nil) {
        if startStream == nil {
            beginCapture(pc, copyFrames: retryDeadline != nil)
        } else if let output = display, !attachVideo(output) { return }
        screenWatch = Task { [weak self, weak pc] in
            let deadline = retryDeadline ?? ContinuousClock.now.advanced(by: .seconds(8))
            var startup = LiveVideo.Startup()
            let watchStart = ContinuousClock.now
            var nextReport = watchStart
            var progress = LiveVideo.Progress()
            while let self, let pc, self.peer === pc, !self.ending, !Task.isCancelled {
                guard LiveDisplay.canCapture(self.primary) else {
                    self.fail("Screen sharing stopped. Unlock your Mac and check display access.")
                    return
                }
                let frames = self.display?.frames ?? 0
                if frames == 0 {
                    guard ContinuousClock.now < deadline else {
                        self.fail("No screen frames arrived. Check Screen Recording access and reopen Scubadive.")
                        return
                    }
                    // A completely static display can go idle after a discarded
                    // startup frame. Request a fresh stream rather than replay it.
                    if retryDeadline == nil, !self.videoReady, event != nil,
                       self.display?.waitingForChange == true,
                       ContinuousClock.now - watchStart >= .milliseconds(600) {
                        self.diagnostic?("Video startup · refreshing idle display")
                        self.stopVideo()
                        self.startVideo(pc, initial: event, retryDeadline: deadline)
                        return
                    }
                    do { try await Task.sleep(for: .milliseconds(25)) } catch { return }
                    continue
                }
                guard let sender = self.videoSender, sender.track?.isEnabled == true else {
                    self.fail("The Live video track is unavailable.")
                    return
                }
                let (encoded, sent, bytes, _) = await Self.counters(pc, sender: sender)
                guard self.peer === pc, !self.ending, !Task.isCancelled else { return }
                if ContinuousClock.now >= nextReport || !self.videoReady && sent > 0 {
                    self.diagnostic?("Video submitted=\(frames) framesEncoded=\(encoded) framesSent=\(sent) bytesSent=\(bytes) encoder=\(self.screenEncoder.route)")
                    if let audio = self.audioSender, audio.track?.isEnabled == true {
                        let stats = await Self.counters(pc, sender: audio)
                        guard self.peer === pc, !self.ending, !Task.isCancelled else { return }
                        self.diagnostic?("Microphone packetsSent=\(stats.packets) bytesSent=\(stats.bytes)")
                    }
                    nextReport = .now.advanced(by: .seconds(sent > 0 ? 15 : 2))
                }
                let stalled = progress.stalled(submitted: frames, sent: sent)
                if sent == 0 || bytes == 0 {
                    guard ContinuousClock.now < deadline else {
                        self.fail("Screen capture started, but no video was sent. Try again or switch to voice only.")
                        return
                    }
                    if retryDeadline == nil, !self.videoReady, event != nil,
                       startup.shouldRestart(submitted: frames, sent: sent) {
                        // Replace only the failed source. Keep the paid session,
                        // screen exclusions, audio gate and original timeout.
                        self.diagnostic?("Video startup stalled · restarting capture once · submitted=\(frames) encoded=\(encoded)")
                        self.stopVideo()
                        self.startVideo(pc, initial: event, retryDeadline: deadline)
                        return
                    }
                    let delay = ContinuousClock.now - watchStart < .seconds(1) ? 30 : 150
                    do { try await Task.sleep(for: .milliseconds(delay)) } catch { return }
                    continue
                }
                if stalled {
                    self.fail("Screen video stopped sending. Check your connection and start Live again.")
                    return
                }
                if !self.videoReady, let event {
                    self.videoReady = true
                    self.setMuted(self.muted)
                    guard self.peer === pc else { return }
                    self.applyOutputPolicy()
                    self.diagnostic?("First screen frame sent by WebRTC.")
                    self.onEvent?(event)
                    nextReport = .now.advanced(by: .seconds(2))
                }
                do { try await Task.sleep(for: .seconds(1)) } catch { return }
            }
        }
    }

    private func attachVideo(_ output: LiveDisplay) -> Bool {
        guard started, !ending, display === output, video == nil else { return false }
        let track = mediaFactory.videoTrack(with: output.source, trackId: "primary")
        video = track
        videoSender?.track = track
        guard videoSender?.track?.isEnabled == true else {
            fail("WebRTC couldn’t attach the screen video track.")
            return false
        }
        output.enable()
        return true
    }

    private func beginCapture(_ pc: RTCPeerConnection, copyFrames: Bool) {
        let generation = videoGeneration
        startStream = Task {
            do {
                try check(pc)
                guard generation == videoGeneration else { return }
                let priorApps = Set(NSWorkspace.shared.runningApplications.map(\.processIdentifier))
                let content = try await SCShareableContent.excludingDesktopWindows(false, onScreenWindowsOnly: false)
                try check(pc)
                guard generation == videoGeneration else { return }
                guard CGPreflightScreenCaptureAccess(), CGMainDisplayID() == primary,
                      let screen = content.displays.first(where: { $0.displayID == primary }),
                      screen.width > 0, screen.height > 0 else { throw Failure("Primary display unavailable.") }
                let privacy = ScreenPrivacy.current
                let filter = try privacy.filter(content, display: screen, excluding: getpid())
                let config = SCStreamConfiguration()
                let size = LiveVideo.size(width: screen.width, height: screen.height)
                config.width = size.width
                config.height = size.height
                self.diagnostic?("Video size \(size.width)×\(size.height)")
                config.minimumFrameInterval = CMTime(value: 1, timescale: 8)
                config.queueDepth = 5
                config.pixelFormat = kCVPixelFormatType_420YpCbCr8BiPlanarVideoRange
                config.showsCursor = true
                config.capturesAudio = false
                let source = mediaFactory.videoSource(forScreenCast: true)
                let output = LiveDisplay(display: primary, source: source, copyFrames: copyFrames) { [weak self = self, weak pc = pc] reason in
                    DispatchQueue.main.async {
                        guard let self, let pc, self.peer === pc, !self.ending, self.videoGeneration == generation else { return }
                        self.fail(reason)
                    }
                }
                let capture = SCStream(filter: filter, configuration: config, delegate: output)
                try capture.addStreamOutput(output, type: .screen, sampleHandlerQueue: output.queue)
                display = output
                stream = capture
                if started && !attachVideo(output) { return }
                try await capture.startCapture()
                if peer !== pc || ending || generation != videoGeneration {
                    try? await capture.stopCapture()
                    return
                }
                // New processes start outside the filter. Refresh the allowed
                // set after launches so new, permitted apps become visible.
                guard !privacy.apps.isEmpty else { return }
                var known = priorApps
                while !Task.isCancelled, peer === pc, !ending, generation == videoGeneration {
                    try await Task.sleep(for: .seconds(1))
                    let running = Set(NSWorkspace.shared.runningApplications.map(\.processIdentifier))
                    guard running != known else { continue }
                    let fresh = try await SCShareableContent.excludingDesktopWindows(false, onScreenWindowsOnly: false)
                    guard peer === pc, !ending, generation == videoGeneration,
                          let display = fresh.displays.first(where: { $0.displayID == primary }) else { throw Failure("Screen unavailable.") }
                    try await capture.updateContentFilter(privacy.filter(fresh, display: display, excluding: getpid()))
                    known = running
                }
            } catch {
                if peer === pc && !ending && generation == videoGeneration { fail("Couldn’t share the primary display. Check Screen Recording access.") }
            }
        }
    }

    private func receive(_ data: Data) {
        guard let event = try? JSONSerialization.jsonObject(with: data) as? [String: Any],
              let type = event["type"] as? String else { return }
        if type == "session.started" { startMedia(event); return }
        // An explicit server rejection can arrive on the negotiated channel
        // after successful SDP exchange. Do not retry once media startup has
        // begun, even while the first video frame is still in flight.
        if type == "error", !started, !ending, let retry = rejectedTicket,
           let error = event["error"] as? [String: Any], error["code"] as? String == "internal_error" {
            diagnostic?("Instant Connect · internal_error before session.started · closing ticket")
            close()
            retry()
            return
        }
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

    // send(session.close) has already detached both senders and silenced
    // playback. Keep only the old transport alive for the acknowledgment.
    func drainClose() {
        guard ending else { close(); return }
        diagnostic = nil
        onFailure = nil
        onEvent = { [weak self] event in
            if event["type"] as? String == "session.closed" { self?.close() }
        }
        Task { [self] in
            try? await Task.sleep(for: .seconds(15))
            if ending { close() }
        }
    }

    func setMuted(_ value: Bool) {
        muted = value
        if value || ending {
            builtIn?.permitInput(false)
            mic?.isEnabled = false
            audioSender?.track = nil
            mic = nil
            return
        }
        // A text-only call never attaches the microphone. Wait for the
        // first transmitted frame and an explicit switch back to voice.
        guard videoReady, mic == nil else { return }
        guard AVCaptureDevice.authorizationStatus(for: .audio) == .authorized else {
            fail("Allow microphone access before switching to voice.")
            return
        }
        let constraints = RTCMediaConstraints(mandatoryConstraints: nil, optionalConstraints: nil)
        let track = mediaFactory.audioTrack(with: mediaFactory.audioSource(with: constraints), trackId: "microphone")
        mic = track
        audioSender?.track = track
        guard audioSender?.track != nil else { fail("WebRTC couldn’t attach the microphone track."); return }
        guard builtIn?.permitInput(true) != false else {
            fail("Couldn’t open the built-in mic. Check Live input in Settings.")
            return
        }
        diagnostic?(builtIn == nil ? "Live microphone · system default" : "Live microphone · built-in")
    }

    private func stopMedia() {
        if started && !ending {
            diagnostic?("Screen video stopped. Frames submitted=\(display?.frames ?? 0)")
        }
        ending = true
        applyOutputPolicy()
        videoReady = false
        builtIn?.permitInput(false)
        mic?.isEnabled = false
        audioSender?.track = nil
        mic = nil
        stopVideo()
    }

    private func stopVideo() {
        videoGeneration += 1
        screenWatch?.cancel()
        screenWatch = nil
        startStream?.cancel()
        startStream = nil
        display?.stop()
        video?.isEnabled = false
        videoSender?.track = nil
        video = nil
        display = nil
        if let capture = stream {
            stream = nil
            Task { try? await capture.stopCapture() }
        }
    }

    private func fail(_ reason: String) {
        let notify = onFailure
        diagnostic?(reason)
        close()
        notify?(reason)
    }

    func close() {
        rejectedTicket = nil
        prepared?.cancel()
        prepared = nil
        configuration = nil
        project = nil
        expiresAt = 0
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
    nonisolated func peerConnection(_ pc: RTCPeerConnection, didAdd stream: RTCMediaStream) {
        Task { @MainActor [weak self] in
            if self?.peer === pc { self?.applyOutputPolicy() }
        }
    }
    nonisolated func peerConnection(_ pc: RTCPeerConnection, didAdd rtpReceiver: RTCRtpReceiver, streams: [RTCMediaStream]) {
        Task { @MainActor [weak self] in
            if self?.peer === pc { self?.applyOutputPolicy() }
        }
    }
    nonisolated func peerConnection(_ pc: RTCPeerConnection, didRemove stream: RTCMediaStream) {}
    nonisolated func peerConnectionShouldNegotiate(_ pc: RTCPeerConnection) {}
    nonisolated func peerConnection(_ pc: RTCPeerConnection, didGenerate candidate: RTCIceCandidate) {}
    nonisolated func peerConnection(_ pc: RTCPeerConnection, didRemove candidates: [RTCIceCandidate]) {}
}
