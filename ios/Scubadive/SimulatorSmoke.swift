#if DEBUG && targetEnvironment(simulator)
import Foundation

// Exercise the exact request and response codecs with no network, hardware,
// Keychain or saved preferences. The test marker is never a real credential.
@MainActor private func liveSmoke() throws {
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

// Only invoked on a test simulator with a temporary invitation from the
// Mac discard sink or instrumented browser. No microphone or display capture.
@MainActor func simulatorSmoke(_ session: Session) async {
    if CommandLine.arguments.contains("--scuba-live-test") {
        let output = URL.documentsDirectory.appendingPathComponent("scuba-live-result")
        do {
            try liveSmoke()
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
                            stage = "muted manual reconnect"
                            session.reconnect()
                            for _ in 0..<350 {
                                if session.connected { break }
                                try await Task.sleep(for: .milliseconds(100))
                            }
                            guard session.phase == .muted, PairingStore.read()?.disconnected == false,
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
