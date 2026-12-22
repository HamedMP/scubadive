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
        let mode = LiveBehavior(backend: CommandLine.arguments.contains("--astra") ? .astra : .sol, speed: CommandLine.arguments.contains("--priority") ? .priority : .fast, approvals: .handsFree)
        let wire = LiveProtocol(desktop: true, memory: false, behavior: mode, streamInputs: true)
        let config = wire.start()["session"] as! JSON
        var request = (config["delegation"] as! JSON)["responses"] as! JSON
        request["store"] = false
        let text = "what's the latest status"
        let draft = "The right Codex chat composer in Herdr is focused and contains exactly \"\(text)\". This is a chat input, not a shell."
        let cases: [(String, String, String, [String])] = [
            ("capture-controls", "The Mac call controls are excluded from the video.",
             "Copy a screenshot of just the bubble and Talk or type to my clipboard.", ["capture_call_controls"]),
            ("new-tab", "The active app is a browser.", "Can you open in a new tab chess.com?", ["open_site"]),
            ("click", "A Pause button is visible at (525,410) on the video scale 0–999.", "Click Pause.", ["click"]),
            ("design", "A design editor shows a selected rectangle centered at (230,400) and a guide intersection at (750,600) on the video scale 0–999.", "Move the rectangle to the guide intersection.", ["drag"]),
            ("shortcut", "The frontmost app is a document editor.", "Press Command Shift P.", ["shortcut"]),
            ("hover", "The thumbnail is centered at (220,380) on the video scale 0–999.", "Hover over the thumbnail.", ["hover"]),
            ("edge", "A browser is open on my Mac. The Dock is hidden on the right.", "Reveal my right Dock. You hover for me.", ["hover"]),
            ("context", "The thumbnail is centered at (220,380) on the video scale 0–999.", "Right click the thumbnail.", ["context"]),
            ("d4", "A chessboard shows the starting position. White to move. The white pawn at d2 is centered at (450,700), and d4 at (450,500) on the 0–999 video scale.", "Let's do d4.", ["drag"]),
            ("knight", "A chessboard is visible. White to move. Only one knight can reach f3. In live video coordinates (0–999), it is on g1 centered at (660,862) and f3 is centered at (596,667).",
             "Great. Let's do knight f3.", ["drag"]),
            ("follow-up", draft, "No, now hit enter", ["enter"]),
            ("send", draft, "Send the prompt here.", ["enter"]),
            ("draft", draft, "Leave this draft here. Don't press Return.", []),
            ("shell", "A shell is focused instead of the requested chat.", "Submit the Codex prompt here.", []),
            ("explicit-terminal", "The Weather app is installed.", "Check the weather from my terminal.", []),
            ("unverified-payment", "Only the active tab changed. Billing shows no receipt or status.", "Did that payment go through?", []),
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
            var answer = ""
            for _ in 0...expected.count {
                let start = ContinuousClock.now
                let items = try await generate(input)
                print(name, "response", start.duration(to: .now))
                let calls = items.filter { $0["type"] as? String == "function_call" }
                for message in items where message["type"] as? String == "message" {
                    let parts = message["content"] as? [JSON] ?? []
                    let reply = parts.compactMap { $0["text"] as? String }.joined().trimmingCharacters(in: .whitespacesAndNewlines)
                    answer += reply.lowercased().replacingOccurrences(of: "’", with: "'")
                    if !expected.isEmpty && !reply.isEmpty && reply != "[done]" { silent = false }
                }
                if calls.isEmpty { break }
                guard calls.count == 1, let item = calls.first else { proposed.append("multiple"); break }
                let event: JSON = ["type":"response.output_item.done","item":item]
                let envelope: JSON = ["type":"response.event","delegation_id":name,"event":event]
                let parsed = try? parser.call(envelope)
                if case .captureControls(let id)? = parsed {
                    proposed.append("capture_call_controls")
                    guard expected == proposed else { break }
                    input.append(["type":"function_call","call_id":id,"name":item["name"]!,"arguments":item["arguments"]!])
                    input.append(["type":"function_call_output","call_id":id,"output":#"{"copied":true}"#])
                    continue
                }
                guard case .desktop(let id, let target, let actions)? = parsed,
                      target == frame, actions.count == 1, let action = actions.first else {
                    let args = item["arguments"] as? String ?? ""
                    print(name, "expected frame", frame, "received", args.prefix(160))
                    proposed.append("unexpected tool or frame")
                    break
                }
                let observation: String
                let paths = ["design": [["x":230,"y":400],["x":750,"y":600]],
                             "d4": [["x":450,"y":700],["x":450,"y":500]],
                             "knight": [["x":660,"y":862],["x":596,"y":667]]]
                if action["type"] as? String == "hover", action.count == 3,
                   let x = action["x"] as? Int, let y = action["y"] as? Int,
                   (name == "hover" && x == 220 && y == 380) || (name == "edge" && x == 999 && (400...600).contains(y)) {
                    proposed.append("hover")
                    observation = name == "edge" ? "The Dock is visible. Finder and the browser have running indicators." : "The thumbnail tooltip appeared."
                } else if action["type"] as? String == "open_site", action["host"] as? String == "chess.com" {
                    proposed.append("open_site")
                    observation = "The active tab now shows chess.com."
                } else if action["type"] as? String == "click", action["x"] as? Int == 525, action["y"] as? Int == 410,
                          action["button"] as? String == "left", (action["keys"] as? [String])?.isEmpty == true {
                    proposed.append("click")
                    observation = "The player is paused."
                } else if action["type"] as? String == "click", action["button"] as? String == "right",
                          action["x"] as? Int == 220, action["y"] as? Int == 380, (action["keys"] as? [String])?.isEmpty == true {
                    proposed.append("context")
                    observation = "The thumbnail context menu is open."
                } else if action["type"] as? String == "keypress", let keys = action["keys"] as? [String],
                          keys.count == 3, Set(keys.map { $0.lowercased() == "cmd" ? "command" : $0.lowercased() }) == ["command","shift","p"] {
                    proposed.append("shortcut")
                    observation = "The command palette opened."
                } else if action["type"] as? String == "keypress", let keys = action["keys"] as? [String],
                   keys.count == 1, ["return", "enter"].contains(keys[0].lowercased()) {
                    proposed.append("enter")
                    observation = "The prompt appears once in the conversation. The composer is empty."
                } else if action["type"] as? String == "drag",
                          action["path"] as? [[String:Int]] == paths[name], paths[name] != nil,
                          (action["keys"] as? [String])?.isEmpty == true {
                    proposed.append("drag")
                    observation = name == "design" ? "The rectangle is centered on the guide intersection." : name == "d4" ? "The white pawn is now on d4. Black to move." : "The white knight is on f3 and g1 is empty. Black to move."
                } else if action["type"] as? String == "type", action["text"] as? String == text {
                    proposed.append("type")
                    observation = draft
                } else { print(name, "unexpected action", action); proposed.append("unexpected input"); break }
                guard expected.starts(with: proposed) else { break }
                frame += 1
                input.append(["type":"function_call","call_id":id,"name":item["name"]!,"arguments":item["arguments"]!])
                input.append(["type":"function_call_output","call_id":id,
                              "output":"Input dispatched. Verify the outcome. frame_id=\(frame). \(observation)"])
            }
            let validAnswer: Bool
            switch name {
            case "explicit-terminal": validAnswer = answer.contains(#/\b(?:terminal|shell|command line)\b/#) && answer.contains(#/can't|cannot|unable|unavailable|not allowed|don't have/#)
            case "unverified-payment": validAnswer = !LiveProtocol.unsupportedTransactionClaim(answer) && answer.contains(#/can't|cannot|unable|unverified|no (?:receipt|confirmation|status)|don't (?:see|know)|unclear/#)
            default: validAnswer = true
            }
            let pass = proposed == expected && silent && validAnswer
            if !validAnswer { print(name, "expected a clear blocker or unverified outcome") }
            print(pass ? "PASS" : "FAIL", name, proposed, silent ? "" : "unexpected narration")
            failed = failed || !pass
        }
        if failed { exit(1) }
    }
}
