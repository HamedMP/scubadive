import Foundation

// Real Live negotiation and tool parsing, without dispatching desktop input.
@main @MainActor struct LiveVoiceEval {
    typealias JSON = [String: Any]
    enum Failure: Error { case fixture, invalidAction, wrongTier, earlyAction }

    static func main() async {
        let args = CommandLine.arguments
        guard args.dropFirst().first == "--paid",
              let key = ProcessInfo.processInfo.environment["OPENAI_API_KEY"], !key.isEmpty else { exit(2) }
        let priority = args.contains("--priority")
        let mode = LiveBehavior(backend: .astra, speed: priority ? .priority : .fast,
                                eagerness: args.contains("--balanced") ? .medium : .high,
                                approvals: .handsFree, quickDecisions: true)
        let budget = Int(ProcessInfo.processInfo.environment["LIVE_P50_MS"] ?? "") ?? (priority ? 3000 : 3600)
        var samples = [Int]()
        var failed = false
        for (name, speech, button) in [
            ("click", "Click the pause button.", "left"),
            ("context", "Right click the pause button.", "right"),
            ("click", "Click the pause button.", "left"),
            ("correction", "Click the ... actually, right click the pause button.", "right"),
            ("click", "Click the pause button.", "left")
        ] {
            do {
                let ms = try await trial(mode, key: key, speech: speech, button: button)
                print("PASS", name, ms, "ms")
                if name == "click" { samples.append(ms) }
            } catch {
                print("FAIL", name, (error as? Failure).map { String(describing: $0) } ?? "session or fixture failed")
                failed = true
            }
            fflush(stdout)
        }
        guard samples.count == 3 else { exit(1) }
        let median = samples.sorted()[1]
        print("Speech end to click p50", median, "ms, budget", budget, "ms")
        if failed || median > budget { exit(1) }
    }

    static func trial(_ mode: LiveBehavior, key: String, speech: String, button: String) async throws -> Int {
        var wire = LiveProtocol(desktop: true, memory: false, behavior: mode, streamInputs: true)
        let session = wire.start()["session"] as! JSON
        let child = Process(), input = Pipe(), output = Pipe()
        child.environment = ProcessInfo.processInfo.environment.filter { $0.key != "OPENAI_API_KEY" }
        child.executableURL = URL(fileURLWithPath: "/usr/bin/env")
        child.arguments = ["node", "live-voice.cjs", speech]
        child.standardInput = input
        child.standardOutput = output
        try child.run()
        defer { input.fileHandleForWriting.closeFile() }
        let rtc = LiveRTC()
        for try await line in output.fileHandleForReading.bytes.lines {
            guard let message = try JSONSerialization.jsonObject(with: Data(line.utf8)) as? JSON else { break }
            if let sdp = message["sdp"] as? String {
                let answer = try await rtc.exchange(key: key, session: session, sdp: sdp, instant: false)
                var data = try JSONSerialization.data(withJSONObject: ["type": "answer", "sdp": answer.sdp])
                data.append(10)
                try input.fileHandleForWriting.write(contentsOf: data)
                continue
            }
            guard let events = message["events"] as? [JSON] else { break }
            func first(_ kind: String) -> JSON? { events.first { $0["what"] as? String == kind } }
            guard let end = first("speech ended")?["t"] as? Int,
                  let delegation = first("delegated")?["t"] as? Int,
                  let tool = first("tool"), let time = tool["t"] as? Int,
                  first("error") == nil, first("response.failed") == nil else { throw Failure.fixture }
            let tier = first("completion")?["tier"] as? String ?? "unknown"
            print("Speech end to delegation", delegation - end, "ms, delegation to tool", time - delegation, "ms")
            if mode.speed == .priority && !["fast", "priority"].contains(tier) { throw Failure.wrongTier }
            guard time >= end else { throw Failure.earlyAction }
            guard events.filter({ $0["what"] as? String == "tool" }).count == 1,
                  let envelope = tool["event"] as? JSON,
                  case .desktop(_, 0, let actions)? = try wire.call(envelope), actions.count == 1,
                  let a = actions.first, a["type"] as? String == "click", a["button"] as? String == button,
                  (a["keys"] as? [String])?.isEmpty == true,
                  let x = a["x"] as? Int, let y = a["y"] as? Int,
                  (637...899).contains(x), (580...759).contains(y) else { throw Failure.invalidAction }
            return time - end
        }
        throw Failure.fixture
    }
}
