#if DEBUG && targetEnvironment(simulator)
import Foundation

// Only invoked on a test simulator with a temporary invitation from the
// synthetic Mac receiver. Never use a hardware microphone or screen here.
@MainActor func simulatorSmoke(_ session: Session) async {
    let displayTest = CommandLine.arguments.contains("--scuba-display-test")
    guard displayTest || CommandLine.arguments.contains("--scuba-smoke") else { return }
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
                if session.connected { stage = "screen grant" }
                if session.screenAvailable { stage = "first frame" }
                if let first = session.frame {
                    stage = "next frame"
                    try await Task.sleep(for: .seconds(2))
                    guard let next = session.frame, first !== next, next.size.width == 1280 else { break }
                    try "FRAMES".write(to:result,atomically:true,encoding:.utf8)
                    for _ in 0..<150 {
                        try await Task.sleep(for: .milliseconds(100))
                        if !session.screenAvailable && !session.viewing && session.frame == nil {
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
        let link = WebLink(secret: invite.secret, onLost: {})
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
        // A sample of -1 is nearly silent but all slashes in base64.
        // Check a sustained stream past the mic timeout and a second turn.
        for turn in 1...2 {
            try await check("/start", turn: turn)
            for seq in 1...25 {
                let pcm = Data(repeating: turn == 1 ? 0xff : 0, count: 3840)
                try await check("/audio", turn: turn, seq: seq, pcm: pcm)
                try await Task.sleep(for: .milliseconds(80))
            }
            try await check("/mute", turn: turn)
        }
        try await check("/end", turn: 2)
        try "PASS".write(to:result,atomically:true,encoding:.utf8)
    } catch {
        let failure = "FAIL \(stage) \((error as NSError).domain) \((error as NSError).code)"
        try? failure.write(to:result,atomically:true,encoding:.utf8)
    }
}
#endif
