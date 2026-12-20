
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
        let session = LiveRTC()
        let config = RTCConfiguration()
        config.sdpSemantics = .unifiedPlan
        let constraints = RTCMediaConstraints(mandatoryConstraints: nil, optionalConstraints: nil)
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
            let video = factory.videoTrack(with: source, trackId: "primary")
            session.video = video
            sender.track = video
            session.display = LiveDisplay(display: 0, source: source) { _ in fatalError("Unexpected capture") }
            precondition(sender.track?.isEnabled == true)
            precondition(session.setScreenShared(false))
            precondition(sender.track == nil && !video.isEnabled && session.display == nil)
            precondition(session.peer === pc && session.events === channel && !session.ending)
            precondition(session.videoGeneration == generation + 1)
        }
        print("PASS WebRTC video sender detaches twice and retains the peer and event channel")
    }
}
