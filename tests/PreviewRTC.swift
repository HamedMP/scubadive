
// Appended only to the native preview build. No SDP, microphone, capture
// stream or remote peer. Use the actual sender to check video detachment.
extension LiveRTC {
    static func checkStartupFailure() {
        let session = LiveRTC()
        let failure = Data(#"{"type":"error","error":{"code":"internal_error"}}"#.utf8)
        let denied = Data(#"{"type":"error","error":{"code":"invalid_request_error"}}"#.utf8)
        var retries = 0
        var forwarded = 0
        session.onEvent = { _ in forwarded += 1 }
        session.receive(failure)
        precondition(retries == 0 && forwarded == 1) // Standard WebRTC.
        session.rejectedTicket = {
            precondition(session.peer == nil && session.events == nil && session.rejectedTicket == nil)
            retries += 1
        }
        session.receive(denied)
        precondition(forwarded == 2 && retries == 0)
        session.started = true
        session.receive(failure)
        precondition(forwarded == 3 && retries == 0)
        session.started = false
        session.receive(failure)
        session.receive(failure)
        precondition(retries == 1 && forwarded == 3)
        session.rejectedTicket = { fatalError("Retry after Stop") }
        session.close()
        session.receive(failure)
        print("PASS one retry for rejected Instant Connect, none on standard calls, invalid requests, media start or Stop")
    }

    static func checkWorkspacePause() {
        checkStartupFailure()
        checkScreenEncoder()
        precondition(standbyLifetime(expiresAt: 18000, now: 0) == 17990)
        precondition(standbyLifetime(expiresAt: 100, now: 93) == 0)
        precondition(standbyLifetime(expiresAt: 90, now: 93) == 0)
        precondition(standbyLifetime(expiresAt: 99999, now: 1) == 18000)
        print("PASS prepared connection respects ticket expiry and activation margin")
        let session = LiveRTC()
        let config = RTCConfiguration()
        config.sdpSemantics = .unifiedPlan
        let constraints = RTCMediaConstraints(mandatoryConstraints: nil, optionalConstraints: nil)
        // The Mac framework must actually initialize the injected device.
        // An offer or standby session alone must leave the microphone closed.
        let device = LiveBuiltInAudio()
        let pinned = makeFactory(device)
        let standby = pinned.peerConnection(with: config, constraints: constraints, delegate: nil)!
        precondition(standby.addTransceiver(of: .audio) != nil)
        precondition(device.isInitialized && device.permitInput(false))
        standby.close()
        print("PASS built-in audio device initializes with capture gated in standby")
        let factory = makeFactory(nil)
        let pc = factory.peerConnection(with: config, constraints: constraints, delegate: session)!
        session.peer = pc
        defer { session.close() }
        let initVideo = RTCRtpTransceiverInit()
        initVideo.direction = .sendOnly
        let sender = pc.addTransceiver(of: .video, init: initVideo)!.sender
        let channel = pc.dataChannel(forLabel: "offline", configuration: RTCDataChannelConfiguration())!
        session.events = channel
        session.videoSender = sender
        session.videoReady = true
        for generation in 0..<2 {
            let source = factory.videoSource(forScreenCast: true)
            let output = LiveDisplay(display: 0, source: source) { _ in fatalError("Unexpected capture") }
            session.display = output
            session.started = false
            precondition(!session.attachVideo(output) && sender.track == nil)
            session.started = true
            precondition(session.attachVideo(output))
            guard let video = session.video else { fatalError("Missing video track") }
            precondition(sender.track?.isEnabled == true && !session.attachVideo(output))
            precondition(session.setScreenShared(false))
            precondition(sender.track == nil && !video.isEnabled && session.display == nil)
            precondition(!session.attachVideo(output) && sender.track == nil)
            precondition(session.peer === pc && session.events === channel && !session.ending)
            precondition(session.videoGeneration == generation + 1)
        }
        print("PASS WebRTC video sender detaches twice and retains the peer and event channel")
    }
}

extension LiveRTC {
    // Exercise the same encoder as the negotiated Live screen track, including
    // SPS/PPS and IDR framing needed by a receiver joining a running stream.
    static func checkScreenEncoder() {
        let codec = RTCVideoCodecInfo(name: "H264", parameters: ["packetization-mode": "1", "profile-level-id": "42e01f"])
        let factory = LiveScreenEncoderFactory()
        let encoder = factory.createEncoder(codec)!
        guard let identifier = ScreenCompression.softwareID else {
            print("SKIP software H.264 unavailable on this Mac")
            return
        }
        let settings = RTCVideoEncoderSettings()
        settings.name = "H264"
        settings.width = 320
        settings.height = 240
        settings.startBitrate = 500
        settings.maxFramerate = 8
        precondition(encoder is LiveScreenEncoder)
        var buffer: CVPixelBuffer?
        precondition(CVPixelBufferCreate(nil, 320, 240, kCVPixelFormatType_32BGRA, nil, &buffer) == kCVReturnSuccess)
        let pixels = buffer!
        CVPixelBufferLockBaseAddress(pixels, [])
        memset(CVPixelBufferGetBaseAddress(pixels)!, 100, CVPixelBufferGetDataSize(pixels))
        CVPixelBufferUnlockBaseAddress(pixels, [])
        for run in 1...2 {
            let ready = DispatchSemaphore(value: 0)
            encoder.setCallback { image, _ in
                guard image.frameType == .videoFrameKey else { return true }
                let bytes = [UInt8](image.buffer)
                var types = Set<UInt8>()
                for i in bytes.indices.dropLast(4) where bytes[i] == 0 && bytes[i+1] == 0 && bytes[i+2] == 0 && bytes[i+3] == 1 {
                    types.insert(bytes[i+4] & 31)
                }
                precondition(types.isSuperset(of: [7, 8, 5]))
                precondition(image.encodedWidth == 320 && image.encodedHeight == 240)
                ready.signal()
                return true
            }
            precondition(encoder.startEncode(with: settings, numberOfCores: 4) == 0)
            for i in 0..<8 {
                let frame = RTCVideoFrame(buffer: RTCCVPixelBuffer(pixelBuffer: pixels), rotation: ._0,
                                          timeStampNs: Int64(run * 10 + i) * 125_000_000)
                let type = i == 0 ? RTCFrameType.videoFrameKey : .videoFrameDelta
                precondition(encoder.encode(frame, codecSpecificInfo: nil, frameTypes: [NSNumber(value: type.rawValue)]) == 0)
            }
            precondition(ready.wait(timeout: .now() + 3) == .success)
            print("Encoder route", factory.route)
            precondition(encoder.release() == 0)
        }
        print("PASS H.264 emits WebRTC keyframes across repeated screen starts")

        // Reject startup, fail a submission, or emulate a driver which accepts
        // a frame but never delivers it. The software path is real in all cases.
        final class Busy: ScreenCompression {
            enum Fault { case unavailable, rejected, stalled, midCall }
            let fault: Fault
            var delayed: ((RTCEncodedImage?) -> Void)?
            init(_ fault: Fault) { self.fault = fault; super.init() }
            override func start(_ settings: RTCVideoEncoderSettings, bitrate: UInt32) -> Bool { fault != .unavailable }
            override func setBitrate(_ bitrateKbit: UInt32) -> Bool { true }
            override func encode(_ frame: RTCVideoFrame, key: Bool, output: @escaping (RTCEncodedImage?) -> Void) {
                if fault == .midCall && frame.timeStampNs == 123_000_000 {
                    let image = RTCEncodedImage()
                    image.captureTimeMs = 123
                    output(image)
                } else if fault == .rejected { output(nil) } else { delayed = output }
            }
        }
        let frame = RTCVideoFrame(buffer: RTCCVPixelBuffer(pixelBuffer: pixels), rotation: ._0, timeStampNs: 123_000_000)
        let faults: [(Busy.Fault, String)] = [(.unavailable, "unavailable"), (.rejected, "encode"), (.stalled, "stall")]
        for (fault, reason) in faults {
            let busy = Busy(fault)
            let fallback = LiveScreenEncoder(softwareID: identifier, makeHardware: { busy })
            let ready = DispatchSemaphore(value: 0)
            fallback.setCallback { image, _ in
                precondition(image.frameType == .videoFrameKey && image.captureTimeMs == 123)
                ready.signal()
                return true
            }
            precondition(fallback.startEncode(with: settings, numberOfCores: 4) == 0)
            precondition(fallback.setBitrate(700, framerate: 8) == 0)
            precondition(fallback.encode(frame, codecSpecificInfo: nil, frameTypes: []) == 0)
            precondition(ready.wait(timeout: .now() + 3) == .success)
            precondition(fallback.route == "software reason=\(reason)")
            busy.queue.sync { busy.delayed?(RTCEncodedImage()) }
            precondition(fallback.release() == 0)
            precondition(ready.wait(timeout: .now()) == .timedOut)
            print("PASS hardware \(reason) switches a static frame to software and ignores stale output")
        }

        let midCall = LiveScreenEncoder(softwareID: identifier, makeHardware: { Busy(.midCall) })
        let first = DispatchSemaphore(value: 0)
        let resumed = DispatchSemaphore(value: 0)
        midCall.setCallback { image, _ in
            if image.captureTimeMs == 123 { first.signal() }
            else {
                precondition(image.captureTimeMs == 999 && image.frameType == .videoFrameKey)
                resumed.signal()
            }
            return true
        }
        precondition(midCall.startEncode(with: settings, numberOfCores: 4) == 0)
        precondition(midCall.encode(frame, codecSpecificInfo: nil, frameTypes: []) == 0)
        precondition(first.wait(timeout: .now() + 1) == .success)
        precondition(first.wait(timeout: .now() + 0.8) == .timedOut && midCall.route == "hardware")
        for ms in [900, 999] {
            let next = RTCVideoFrame(buffer: frame.buffer, rotation: ._0, timeStampNs: Int64(ms) * 1_000_000)
            precondition(midCall.encode(next, codecSpecificInfo: nil, frameTypes: []) == 0)
        }
        precondition(resumed.wait(timeout: .now() + 3) == .success)
        precondition(midCall.route == "software reason=stall" && midCall.release() == 0)
        precondition(midCall.startEncode(with: settings, numberOfCores: 4) == 0)
        precondition(midCall.route == "hardware" && midCall.release() == 0)
        print("PASS idle stays on hardware, mid-call stall retries newest frame, next start retries hardware")
    }
}
