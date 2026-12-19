#if DEBUG && targetEnvironment(simulator)
import Foundation
import SwiftUI
@preconcurrency import WebRTC
import UIKit

// Exercise the exact request and response codecs with no network, hardware,
// Keychain or saved preferences. The test marker is never a real credential.
@MainActor private func liveSmoke(_ session: Session) throws {
    guard session.mode == .live, session.phase == .idle, session.canOpenLive,
          !session.canStartMacLive, !session.canRequestLive else { throw URLError(.badServerResponse) }
    session.openPhone(pairForLive: true)
    guard session.mode == .pairForLive else { throw URLError(.badServerResponse) }
    session.openLive()
    session.openPhone()
    guard session.mode == .phone, !session.canStartMacLive else { throw URLError(.badServerResponse) }
    session.openLive()
    guard session.mode == .live, !session.viewing else { throw URLError(.badServerResponse) }

    let token = String(repeating: "0123456789abcdef", count: 4)
    let hint = "Reports in Numbers → \"Recents\""
    let data = try LiveCall.offerBody("offer-sdp", hint: hint)
    let request = try LiveCall.hostedRequest(data, invite: token)
    typealias Object = [String: Any]
    guard request.url?.absoluteString == "https://scubadive.dev/api/live",
          request.httpMethod == "POST", request.timeoutInterval == 28,
          request.value(forHTTPHeaderField: "Authorization") == "Bearer " + token,
          request.value(forHTTPHeaderField: "Content-Type") == "application/json",
          request.httpBody == data,
          let body = try JSONSerialization.jsonObject(with: data) as? [String: String],
          body == ["sdp": "offer-sdp", "hint": hint]
    else { throw URLError(.badURL) }
    for invalid in ["", String(token.dropLast()), token + "a", token.uppercased(), " " + token, "sk-" + token] {
        guard (try? LiveCall.hostedRequest(data, invite: invalid)) == nil else { throw URLError(.badURL) }
    }

    let offer = try JSONDecoder().decode(LiveCall.Offer.self, from: data)
    let signed = WebLink.signedOffer(offer, pairingKey: token, timestamp: 1777777777)
    guard signed["ts"] == "1777777777", signed["hint"] == hint,
          signed["mac"] == "d8ab00ea4e4e6e17d90d14841b57dc0f2cc744d1bc9d97231322a69f2e13fd21",
          WebLink.signedOffer(offer, pairingKey: token, timestamp: 1777777778)["mac"] != signed["mac"]
    else { throw URLError(.badServerResponse) }
    let macBody = try LiveCall.offerBody(offer.sdp, hint: offer.hint, mac: true)
    let macOffer = try JSONDecoder().decode(LiveCall.Offer.self, from: macBody)
    let mac = WebLink.signedOffer(macOffer, pairingKey: token, timestamp: 1777777777)
    let automaticBody = try LiveCall.offerBody(offer.sdp, hint: offer.hint, mac: true, handsFree: true)
    let automatic = try JSONDecoder().decode(LiveCall.Offer.self, from: automaticBody)
    let automaticSigned = WebLink.signedOffer(automatic, pairingKey: token, timestamp: 1777777777)
    guard automatic.controlsMac, automaticSigned["mode"] == "macHandsFree",
          automaticSigned["mac"] != mac["mac"],
          (try? LiveCall.offerBody(offer.sdp, hint: offer.hint, handsFree: true)) == nil
    else { throw URLError(.badServerResponse) }
    let review = LiveCall.Review(nonce: token, text: "Click", preview: true)
    guard signed["mode"] == nil, mac["mode"] == "mac",
          mac["mac"] == "5518ba4c913875e8a2d9549795da567dbffd9a232ae2d4126240becf5853b735",
          !review.canApprove(hasPreview: false), review.canApprove(hasPreview: true),
          !LiveCall.Review.validNonce("too-short"),
          !LiveCall.Review.validNonce(token + "/") else { throw URLError(.badServerResponse) }
    do {
        _ = try LiveCall.answer(Data(), status: 403, hosted: false, mac: true)
        throw URLError(.badServerResponse)
    } catch {
        let message = error.localizedDescription.lowercased()
        guard message.contains("unlock"), message.contains("save"), message.contains("access") else { throw error }
    }

    let limit = String(repeating: "é", count: 150)
    _ = try LiveCall.offerBody("offer", hint: limit)
    let answer = Data(#"{"sdp":"answer-sdp"}"#.utf8)
    guard (try? LiveCall.offerBody("offer", hint: limit + "a")) == nil,
          (try? LiveCall.offerBody(String(repeating: "a", count: 24576), hint: "")) == nil,
          try LiveCall.answer(answer, status: 200, hosted: false) == "answer-sdp",
          try LiveCall.answer(answer, status: 200, hosted: true) == "answer-sdp",
          (try? LiveCall.answer(answer, status: 401, hosted: true)) == nil,
          (try? LiveCall.answer(answer, status: 404, hosted: false)) == nil,
          (try? LiveCall.answer(Data("{}".utf8), status: 200, hosted: false)) == nil
    else { throw URLError(.badServerResponse) }

    let sdp = "m=audio 9 UDP/TLS/RTP/SAVPF 111\r\na=recvonly\r\n" +
        "m=video 9 UDP/TLS/RTP/SAVPF 96\r\na=rtpmap:96 H264/90000\r\na=recvonly\r\n" +
        "m=application 9 UDP/DTLS/SCTP webrtc-datachannel\r\na=inactive\r\n"
    guard LiveCall.acceptsCamera(sdp),
          !LiveCall.acceptsCamera(sdp.replacingOccurrences(of: "video 9", with: "video 0")),
          !LiveCall.acceptsCamera(sdp.replacingOccurrences(of: "H264", with: "VP8")),
          !LiveCall.acceptsCamera(sdp.replacingOccurrences(of: "90000\r\na=recvonly", with: "90000\r\na=inactive")),
          !LiveCall.acceptsCamera(sdp.replacingOccurrences(of: "90000\r\na=recvonly", with: "90000"))
    else { throw URLError(.badServerResponse) }

    try companionSmoke(token)
    try talkAndReadSmoke()
    let call = LiveCall()
    for kind in ["response.failed", "response.incomplete", "response.cancelled"] {
        let failure = try JSONSerialization.data(withJSONObject: [
            "type": "response.event", "event": ["type": kind, "message": token]
        ] as Object)
        call.receive(failure)
        guard !call.notice.isEmpty, !call.notice.contains(token) else { throw URLError(.badServerResponse) }
        call.receive(Data(#"{"type":"response.event","event":{"type":"response.completed"}}"#.utf8))
        guard call.notice.isEmpty else { throw URLError(.badServerResponse) }
    }
}

@MainActor private func talkAndReadSmoke() throws {
    let call = LiveCall()
    call.setTalkAndRead(true)
    call.simulateTalking()
    func send(_ text: String) { call.receive(Data(text.utf8)) }
    func replies() -> [String] { call.transcript.visibleTurns(repliesOnly: true).map(\.text) }
    let final = #"{"type":"response.event","delegation_id":"first","event":{"type":"response.output_item.done","item":{"type":"message","role":"assistant","content":[{"type":"output_text","text":"Opened."}]}}}"#
    send(#"{"type":"session.input_transcript.delta","delta":"Open Finder."}"#)
    send(#"{"type":"session.delegation.created","delegation":{"id":"first"}}"#)
    send(final.replacingOccurrences(of: "message", with: "function_call"))
    send(final.replacingOccurrences(of: "assistant", with: "user"))
    guard replies().isEmpty else { throw URLError(.badServerResponse) }
    send(final)
    send(final)
    guard replies() == ["Opened."], call.transcript.visibleTurns(repliesOnly: false).map(\.text) == ["Open Finder."]
    else { throw URLError(.badServerResponse) }
    send(#"{"type":"session.output_transcript.delta","delta":"Finder "}"#)
    send(#"{"type":"session.output_transcript.delta","delta":"is open."}"#)
    send(final)
    guard replies() == ["Finder is open."] else { throw URLError(.badServerResponse) }
    send(#"{"type":"session.input_transcript.delta","delta":"Next."}"#)
    send(#"{"type":"response.event","delegation_id":"second","event":{"type":"response.created"}}"#)
    send(final)
    guard replies() == ["Finder is open."] else { throw URLError(.badServerResponse) }
    send(final.replacingOccurrences(of: "first", with: "second"))
    guard replies() == ["Finder is open.", "Opened."] else { throw URLError(.badServerResponse) }
    let card = TranscriptCard(transcript: call.transcript, repliesOnly: true).frame(width: 276)
    guard ImageRenderer(content: card).uiImage?.size.width == 276 else { throw URLError(.badServerResponse) }
    send(#"{"type":"response.event","delegation_id":"second","event":{"type":"response.cancelled"}}"#)
    send(final.replacingOccurrences(of: "first", with: "second"))
    guard replies() == ["Finder is open."] else { throw URLError(.badServerResponse) }
    call.setTalkAndRead(false)
    guard call.muted else { throw URLError(.badServerResponse) }
    call.stop(immediate: true)
    guard call.transcript.turns.isEmpty, replies().isEmpty else { throw URLError(.badServerResponse) }
}

@MainActor private func companionSmoke(_ nonce: String) throws {
    var captions = LiveTranscript()
    captions.append(user: true, text: "Open", id: "1", start: 5, end: 100)
    captions.append(user: false, text: "Done.", id: "2", start: 180, end: 420)
    captions.append(user: true, text: " Finder", id: "3", start: 110, end: 210)
    captions.append(user: true, text: " Finder", id: "3", start: 110, end: 210)
    captions.append(user: true, text: "Next.", id: "4", start: 3000, end: 4000)
    guard captions.turns.map(\.text) == ["Open Finder", "Done.", "Next."],
          captions.turns.map(\.user) == [true, false, true] else { throw URLError(.badServerResponse) }

    let decoder = JSONDecoder()
    func decode(_ x: Int) throws -> LiveCall.Update {
        let doc = """
        {"canvasID":"\(UUID().uuidString)","canvas":{"title":"Trip","text":"Packing","items":["Mask"],
         "style":"checklist","drawing":[{"x":\(x),"y":3,"x2":60,"y2":30,"kind":"box","color":"teal","label":"Dive"}]},
         "review":{"nonce":"\(nonce)","text":"Open app?","preview":false,"approve":"Open app"}}
        """
        return try decoder.decode(LiveCall.Update.self, from: Data(doc.utf8))
    }
    let valid = try decode(1), invalid = try decode(-1)
    guard let page = valid.canvas, page.drawing.first?.label == "Dive", page.items == ["Mask"],
          valid.review?.actionLabel == "Open app", invalid.review == valid.review, invalid.canvas == nil,
          try decoder.decode(LiveCall.Update.self, from: Data(#"{"status":200}"#.utf8)).review == nil
    else { throw URLError(.badServerResponse) }
    let tree = """
    {"canvasID":"\(UUID().uuidString)","canvas":{"title":"Green tree","text":"","items":[],"style":"numbered",
     "drawing":[{"x":0,"y":0,"x2":0,"y2":0,"kind":"path","color":"#032","fill":"green","width":0.5,
                 "d":"M10 40 Q50 0 90 40Z","label":""}]}}
    """
    let drawing = try decoder.decode(LiveCall.Update.self, from: Data(tree.utf8))
    let bad = tree.replacingOccurrences(of: "M10", with: "M999")
    guard let treePage = drawing.canvas, treePage.drawing.first?.vector != nil,
          try decoder.decode(LiveCall.Update.self, from: Data(bad.utf8)).canvas == nil else { throw URLError(.badServerResponse) }
    let cleared = try decoder.decode(LiveCall.Update.self, from: Data(#"{"canvasCleared":true}"#.utf8))
    let unchanged = try decoder.decode(LiveCall.Update.self, from: Data(#"{"status":200}"#.utf8))
    guard cleared.canvasCleared, !unchanged.canvasCleared, !valid.canvasCleared, !invalid.canvasCleared
    else { throw URLError(.badServerResponse) }
    let cards = VStack {
        PhoneCanvasCard(page: treePage)
        TranscriptCard(transcript: captions)
        PhoneCanvasCard(page: page)
    }.frame(width: 276)
    guard let image = ImageRenderer(content: cards).uiImage,
          image.size.width == 276, image.size.height > 100 else { throw URLError(.badServerResponse) }
    for i in 0..<32 { captions.append(user: i % 2 == 0, text: "test", id: nil, start: nil, end: nil) }
    guard captions.turns.count == 24 else { throw URLError(.badServerResponse) }
}

// Only invoked on a test simulator with a temporary invitation from the
// Mac discard sink or instrumented browser. No microphone or display capture.
@MainActor func simulatorSmoke(_ session: Session) async {
    if CommandLine.arguments.contains("--scuba-live-test") {
        let output = URL.documentsDirectory.appendingPathComponent("scuba-live-result")
        do {
            guard let badge = UIImage(named: "badge"), badge.size.width == badge.size.height,
                  badge.size.width >= 256 else { throw URLError(.cannotDecodeContentData) }
            try liveSmoke(session)
            try "PASS".write(to: output, atomically: true, encoding: .utf8)
        } catch {
            try? "FAIL".write(to: output, atomically: true, encoding: .utf8)
        }
        return
    }
    let displayTest = CommandLine.arguments.contains("--scuba-display-test")
    let browserAudio = CommandLine.arguments.contains("--scuba-browser-audio")
    guard displayTest || browserAudio || CommandLine.arguments.contains("--scuba-smoke") else { return }
    let dir = URL.documentsDirectory
    let input = dir.appendingPathComponent("scuba-test-invite")
    let result = dir.appendingPathComponent("scuba-test-result")
    var stage = "invite"
    do {
        let text = try String(contentsOf: input, encoding: .utf8)
        try FileManager.default.removeItem(at: input)
        guard let invite = Invitation(text), invite.origin == nil else { throw URLError(.badURL) }
        if displayTest {
            session.openPhone()
            session.pair(text)
            defer { session.end() }
            try session.code.write(to: dir.appendingPathComponent("scuba-test-answer"), atomically: true, encoding: .utf8)
            stage = "display pairing"
            for _ in 0..<450 {
                try await Task.sleep(for: .milliseconds(100))
                if session.connected, stage == "display pairing", session.code.isEmpty {
                    // The screenshot runner must never capture an approval code.
                    try "READY".write(to: result, atomically: true, encoding: .utf8)
                    stage = "screen grant"
                }
                if session.screenAvailable { stage = "first frame" }
                if let first = session.frame {
                    stage = "next frame"
                    try await Task.sleep(for: .seconds(2))
                    guard let next = session.frame, first !== next, next.size.width == 1280 else { break }
                    try "FRAMES".write(to:result,atomically:true,encoding:.utf8)
                    for _ in 0..<150 {
                        try await Task.sleep(for: .milliseconds(100))
                        if !session.screenAvailable && !session.viewing && session.frame == nil {
                            stage = "intentional disconnect"
                            session.disconnect()
                            session.setForeground(false)
                            session.setForeground(true)
                            try await Task.sleep(for: .seconds(5))
                            guard session.phase == .disconnected, PairingStore.read()?.disconnected == true,
                                  session.frame == nil, !session.viewing, !session.backgroundVoice else {
                                throw URLError(.badServerResponse)
                            }
                            stage = "muted Live reconnect"
                            session.openLive()
                            guard session.phase == .disconnected, session.canStartMacLive,
                                  !session.canRequestLive else { throw URLError(.badServerResponse) }
                            // Reconnect only. Never request a paid call or microphone access.
                            try await session.prepareMacLive()
                            guard session.phase == .muted, session.canRequestLive,
                                  PairingStore.read()?.disconnected == false,
                                  session.code.isEmpty, !session.screenAvailable,
                                  session.frame == nil, !session.viewing else {
                                throw URLError(.badServerResponse)
                            }
                            try "PASS".write(to:result,atomically:true,encoding:.utf8)
                            return
                        }
                    }
                    stage = "stop sharing"
                    break
                }
            }
            throw URLError(.timedOut)
        }
        var link = WebLink(secret: invite.secret, onLost: {})
        defer { link.close() }
        let code = String(format: "%06d", Int.random(in: 0..<1_000_000))
        try code.write(to: dir.appendingPathComponent("scuba-test-answer"), atomically: true, encoding: .utf8)
        stage = "pair"
        let (status, data) = try await link.request("/pair", headers: ["X-Code":code], body:nil)
        guard status == 200,
              let reply = try JSONSerialization.jsonObject(with:data) as? [String:Any],
              reply["screen"] as? Bool == false else { throw URLError(.badServerResponse) }
        func check(_ path: String, turn: Int, seq: Int = 0, pcm: Data? = nil) async throws {
            stage = path
            let headers = ["X-Turn":String(turn),"X-Seq":String(seq)]
            let (response, _) = try await link.request(path, headers:headers, body:pcm)
            guard response == 204 else { throw URLError(.badServerResponse) }
        }
        try await check("/ping", turn: 1)
        if !browserAudio {
            stage = "Live blocked without Mac approval"
            let dummy = try LiveCall.offerBody("v=0\r\n" + String(repeating: "a", count: 8000), hint: "")
            let (denied, _) = try await link.request("/live", headers: [:], body: dummy)
            guard denied == 403 else { throw URLError(.badServerResponse) }
            // The test Mac recognizes this non-negotiable fixture, validates
            // the paired signature locally and rejects a second authorization.
            stage = "signed Live fixture"
            let fixture = try LiveCall.offerBody(
                "v=0\r\nm=audio 9\r\nm=application 9\r\na=setup:actpass\r\na=fingerprint:sha-256 00",
                hint: "Scubadive simulator ✓", mac: true)
            let (accepted, answer) = try await link.request("/live", headers: [:], body: fixture)
            guard try LiveCall.answer(answer, status: accepted, hosted: false) == "v=0\r\ns=Scubadive simulator"
            else { throw URLError(.badServerResponse) }
            stage = "reject duplicate Live start"
            let (duplicate, _) = try await link.request("/live", headers: [:], body: fixture)
            guard duplicate == 403 else { throw URLError(.badServerResponse) }
            stage = "Mac frame and video sender"
            let (videoStatus, frame) = try await link.request("/live/frame", headers: [:], body: nil)
            let config = RTCConfiguration()
            config.sdpSemantics = .unifiedPlan
            let constraints = RTCMediaConstraints(mandatoryConstraints: nil, optionalConstraints: nil)
            guard videoStatus == 200,
                  let peer = WebLink.factory.peerConnection(with: config, constraints: constraints, delegate: nil),
                  let sender = peer.addTransceiver(of: .video, init: RTCRtpTransceiverInit())?.sender
            else { throw URLError(.badServerResponse) }
            let pump = MacVideo(sender: sender)
            guard let display = pump.push(frame), display.size.width / display.size.height > 1.7,
                  sender.track?.trackId == "mac-display" else { throw URLError(.badServerResponse) }
            defer { pump.stop(); peer.close() }
            stage = "Mac action review"
            let (reviewStatus, data) = try await link.request("/live/review", headers: [:], body: nil)
            let update = try JSONDecoder().decode(LiveCall.Update.self, from: data)
            guard reviewStatus == 200, let review = update.review, review.valid, review.preview else { throw URLError(.badServerResponse) }
            let choice = ["X-Live-Nonce": review.nonce, "X-Live-Approved": "true"]
            let (early, _) = try await link.request("/live/decision", headers: choice, body: nil)
            guard early == 409 else { throw URLError(.badServerResponse) }
            stage = "Mac frozen preview"
            let (status, snapshot) = try await link.request("/live/preview", headers: choice, body: nil)
            guard status == 200, let still = UIImage(data: snapshot), still.size.width > display.size.width
            else { throw URLError(.badServerResponse) }
            stage = "Mac approval and end"
            let (allow, _) = try await link.request("/live/decision", headers: choice, body: nil)
            stage = "workspace switch, replay and frame pause"
            for away in [true, false] {
                let (_, packet) = try await link.request("/live/review", headers: [:], body: nil)
                guard let route = try JSONDecoder().decode(LiveCall.Update.self, from: packet).workspace,
                      route.canSwitch, route.away != away else { throw URLError(.badServerResponse) }
                let headers = ["X-Workspace-ID": route.workspaceID.uuidString, "X-Workspace-Away": String(away)]
                let (changed, _) = try await link.request("/live/workspace", headers: headers, body: nil)
                let (replay, _) = try await link.request("/live/workspace", headers: headers, body: nil)
                let (frameStatus, pixels) = try await link.request("/live/frame", headers: [:], body: nil)
                guard changed == 204, replay == 409, frameStatus == (away ? 204 : 200),
                      pixels.isEmpty == away, pump.setSharing(!away), (sender.track == nil) == away,
                      (pump.push(away ? frame : pixels) == nil) == away else { throw URLError(.badServerResponse) }
            }
            let (end, _) = try await link.request("/live/end", headers: [:], body: nil)
            guard allow == 204, end == 204 else { throw URLError(.badServerResponse) }
            try await check("/ping", turn: 1)
        }
        // A sample of -1 is nearly silent but all slashes in base64.
        // Mark browser turn two with +1 to distinguish it from turn one.
        for turn in 1...2 {
            try await check("/start", turn: turn)
            var pcm = Data(repeating: turn == 1 ? 0xff : 0, count: 3840)
            if browserAudio && turn == 2 {
                for i in stride(from: 0, to: pcm.count, by: 2) { pcm[i] = 1 }
            }
            for seq in 1...25 {
                try await check("/audio", turn: turn, seq: seq, pcm: pcm)
                try await Task.sleep(for: .milliseconds(80))
            }
            try await check("/mute", turn: turn)
            if !browserAudio && turn == 1 {
                stage = "trusted reconnect"
                guard let key = reply["key"] as? String, Invitation.hex(key, count: 64) else {
                    throw URLError(.badServerResponse)
                }
                // Drop both live endpoints, then use the same path as launching
                // the phone from a saved pairing. No actual Keychain entry.
                link.close()
                let restored = dir.appendingPathComponent("scuba-test-restored")
                try "restart".write(to: dir.appendingPathComponent("scuba-test-restart"), atomically: true, encoding: .utf8)
                for _ in 0..<300 {
                    if FileManager.default.fileExists(atPath: restored.path) { break }
                    try await Task.sleep(for: .milliseconds(100))
                }
                try FileManager.default.removeItem(at: restored)
                link = WebLink(secret: key, paired: true, onLost: {})
                try await check("/ping", turn: turn)
            }
            if browserAudio {
                // A higher sequence cannot reopen a muted turn. The browser
                // independently checks that this packet never reached playback.
                stage = "late audio after mute"
                let headers = ["X-Turn": String(turn), "X-Seq": "26"]
                let (late, _) = try await link.request("/audio", headers: headers, body: pcm)
                guard late == 409 else { throw URLError(.badServerResponse) }
            }
        }
        if !browserAudio {
            guard link.voiceTools else { throw URLError(.unsupportedURL) }
            try await check("/test-start", turn: 3)
            for seq in 1...5 {
                try await check("/audio", turn: 3, seq: seq, pcm: Data(repeating: 0xff, count: 3840))
            }
            try await check("/mute", turn: 3)
            stage = "voice test playback data"
            let clip = dir.appendingPathComponent("scuba-test-clip")
            for _ in 0..<50 {
                if FileManager.default.fileExists(atPath: clip.path) { break }
                try await Task.sleep(for: .milliseconds(100))
            }
            guard FileManager.default.fileExists(atPath: clip.path) else { throw URLError(.timedOut) }
        }
        try await check("/end", turn: 3)
        try "PASS".write(to:result,atomically:true,encoding:.utf8)
    } catch {
        let failure = "FAIL \(stage) \((error as NSError).domain) \((error as NSError).code)"
        try? failure.write(to:result,atomically:true,encoding:.utf8)
    }
}
#endif
