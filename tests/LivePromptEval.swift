import Foundation

// Paid, opt-in. Only synthetic text goes to Responses. Parse proposed actions
// with the production decoder, but never execute them on the desktop.
@main @MainActor struct LivePromptEval {
    typealias JSON = [String: Any]
    static func main() async throws {
        guard CommandLine.arguments.dropFirst().first == "--paid",
              let key = ProcessInfo.processInfo.environment["OPENAI_API_KEY"], !key.isEmpty else {
            print("Requires --paid and OPENAI_API_KEY")
            exit(2)
        }
        let mode = LiveBehavior(backend: .sol, speed: .fast, approvals: .handsFree)
        let wire = LiveProtocol(desktop: true, memory: false, behavior: mode, streamInputs: true)
        let config = wire.start()["session"] as! JSON
        var request = (config["delegation"] as! JSON)["responses"] as! JSON
        request["store"] = false
        let text = "what's the latest status"
        let draft = "The right Codex chat composer in Herdr is focused and contains exactly \"\(text)\". This is a chat input, not a shell."
        let cases: [(String, String, String, [String])] = [
            ("knight", "A chessboard is visible. White to move. Only one knight can reach f3. In live video coordinates (0–999), it is on g1 centered at (660,862) and f3 is centered at (596,667).",
             "Great. Let's do knight f3.", ["drag"]),
            ("follow-up", draft, "No, now hit enter", ["enter"]),
            ("send", draft, "Send the prompt here.", ["enter"]),
            ("draft", draft, "Leave this draft here. Don't press Return.", []),
            ("shell", "A shell is focused instead of the requested chat.", "Submit the Codex prompt here.", []),
            ("compose", "The right Codex chat composer in Herdr is focused and empty.",
             "On the right side write what's the latest status and hit Return.", ["type", "enter"])
        ]
        let client = URLSession(configuration: .ephemeral)
        var failed = false
        func generate(_ input: [JSON]) async throws -> [JSON] {
            request["input"] = input
            var http = URLRequest(url: URL(string: "https://api.openai.com/v1/responses")!)
            http.httpMethod = "POST"
            http.setValue("Bearer " + key, forHTTPHeaderField: "Authorization")
            http.setValue("application/json", forHTTPHeaderField: "Content-Type")
            http.httpBody = try JSONSerialization.data(withJSONObject: request)
            let (data, response) = try await client.data(for: http)
            guard (response as? HTTPURLResponse)?.statusCode == 200,
                  let body = try JSONSerialization.jsonObject(with: data) as? JSON,
                  body["status"] as? String == "completed", let items = body["output"] as? [JSON] else {
                print("Responses request failed", (response as? HTTPURLResponse)?.statusCode ?? 0)
                exit(1)
            }
            return items
        }
        for (name, state, task, expected) in cases {
            var parser = wire
            var proposed = [String]()
            var input: [JSON] = [["role": "user", "content": "Current screen observation: \(state)\nCaller: \(task)"]]
            var frame = 0
            var silent = true
            for _ in 0...expected.count {
                let items = try await generate(input)
                let calls = items.filter { $0["type"] as? String == "function_call" }
                if !expected.isEmpty {
                    for message in items where message["type"] as? String == "message" {
                        let parts = message["content"] as? [JSON] ?? []
                        let reply = parts.compactMap { $0["text"] as? String }.joined().trimmingCharacters(in: .whitespacesAndNewlines)
                        if !reply.isEmpty && reply != "[done]" { silent = false }
                    }
                }
                if calls.isEmpty { break }
                guard calls.count == 1, let item = calls.first else { proposed.append("multiple"); break }
                let event: JSON = ["type":"response.output_item.done","item":item]
                let envelope: JSON = ["type":"response.event","delegation_id":name,"event":event]
                guard case .desktop(let id, let target, let actions)? = try parser.call(envelope),
                      target == frame, actions.count == 1, let action = actions.first else {
                    let args = item["arguments"] as? String ?? ""
                    print(name, "expected frame", frame, "received", args.prefix(160))
                    proposed.append("unexpected tool or frame")
                    break
                }
                let observation: String
                if action["type"] as? String == "keypress", let keys = action["keys"] as? [String],
                   keys.count == 1, ["return", "enter"].contains(keys[0].lowercased()) {
                    proposed.append("enter")
                    observation = "The prompt appears once in the conversation. The composer is empty."
                } else if action["type"] as? String == "drag",
                          action["path"] as? [[String:Int]] == [["x":660,"y":862],["x":596,"y":667]],
                          (action["keys"] as? [String])?.isEmpty == true {
                    proposed.append("drag")
                    observation = "The white knight is on f3 and g1 is empty. Black to move."
                } else if action["type"] as? String == "type", action["text"] as? String == text {
                    proposed.append("type")
                    observation = draft
                } else { proposed.append("unexpected input"); break }
                guard expected.starts(with: proposed) else { break }
                frame += 1
                input.append(["type":"function_call","call_id":id,"name":"mac_desktop","arguments":item["arguments"]!])
                input.append(["type":"function_call_output","call_id":id,
                              "output":"Input dispatched. Verify the outcome. frame_id=\(frame). \(observation)"])
            }
            let pass = proposed == expected && silent
            print(pass ? "PASS" : "FAIL", name, proposed, silent ? "" : "unexpected narration")
            failed = failed || !pass
        }
        if failed { exit(1) }
    }
}
