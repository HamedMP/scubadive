// Finite-domain specification checks against the actual Live encoder and decoder.
// See docs/live-policy.md for the state space and the limits of these claims.
import Foundation

@main @MainActor
struct LivePolicyCheck {
    typealias JSON = LiveProtocol.JSON
    enum Origin: CaseIterable { case mac, reviewedPhone, handsFreePhone }

    static func main() throws {
        if CommandLine.arguments.dropFirst() == ["--review"] {
            try review()
            return
        }
        try configurations()
        try mediaTargets()
        try shortcuts()
        try replay()
    }

    static func phone(_ wire: LiveProtocol?, hint: String = "") throws -> JSON {
        let sdp = "v=0\r\nm=audio 9\r\nm=application 9\r\na=fingerprint:sha-256 offline\r\na=setup:actpass"
        let data = try PhoneLive.payload(["sdp": sdp, "hint": hint], mac: wire?.phoneOffer())
        return (try JSONSerialization.jsonObject(with: data) as! JSON)["session"] as! JSON
    }

    static func mediaTargets() throws {
        for phone in [false, true] {
            for approval in LiveBehavior.Approvals.allCases {
                let wire = LiveProtocol(desktop: true, memory: true, browsing: true,
                                        behavior: LiveBehavior(approvals: approval), google: true,
                                        streamInputs: true, controlsIPhone: phone)
                let session = wire.start()["session"] as! JSON
                let executor = (session["delegation"] as! JSON)["responses"] as! JSON
                let tools = executor["tools"] as! [JSON]
                let names = tools.map { $0["name"] as! String }
                let video = !phone && approval == .handsFree
                precondition(wire.videoInput == video)
                precondition(phone ? names == ["iphone_control"] : !names.contains("iphone_control"))
                func accepts(_ name: String, _ args: JSON) throws -> Bool {
                    var parser = wire
                    let data = try JSONSerialization.data(withJSONObject: args)
                    let item: JSON = ["type": "function_call", "name": name, "call_id": "test",
                                      "arguments": String(decoding: data, as: UTF8.self)]
                    let event: JSON = ["type":"response.output_item.done", "item":item]
                    do {
                        return try parser.call(["type":"response.event", "delegation_id":"one", "event":event]) != nil
                    } catch LiveProtocol.Failure.invalid { return false }
                }
                var observe: JSON = ["action":"observe", "frame_id":0, "x":0, "y":0, "end_x":0, "end_y":0, "text":""]
                let canObserve = try accepts("iphone_control", observe)
                observe["action"] = "tap"
                let stale = try accepts("iphone_control", observe)
                observe["frame_id"] = 1
                let canTap = try accepts("iphone_control", observe)
                precondition(canObserve == phone && !stale && canTap == phone)
                let click = try accepts("click_target", ["frame_id":0, "x":525, "y":410])
                let injected = try accepts("click_target", ["frame_id":0, "x":525, "y":410, "button":"right"])
                let outside = try accepts("click_target", ["frame_id":0, "x":1000, "y":410])
                precondition(click == video && names.contains("click_target") == video && !injected && !outside)
                let context: JSON = ["type":"click", "x":525, "y":410, "button":"right", "keys":[String]()]
                let rightClick = try accepts("mac_desktop", ["frame_id":0, "actions":[context]])
                precondition(rightClick == video)
                var gesture: JSON = ["frame_id":0, "from_x":450, "from_y":700, "to_x":450, "to_y":500]
                let canDrag = try accepts("drag_between", gesture)
                precondition(canDrag == video && names.contains("drag_between") == video)
                for bad in [true, -1, 1000, 0.5, 700] as [Any] {
                    gesture["to_y"] = bad
                    let accepted = try accepts("drag_between", gesture)
                    precondition(!accepted)
                }
                let screenshot = try accepts("mac_desktop", ["frame_id":0, "actions":[["type":"screenshot"]]])
                let key: JSON = ["type":"keypress", "keys":["command","n"]]
                let newNote = try accepts("mac_desktop", ["frame_id":0, "actions":[key]])
                let twice = try accepts("mac_desktop", ["frame_id":0, "actions":[key,key]])
                precondition(screenshot == (!phone && !video) && newNote == video && !twice)
                let drag: JSON = ["type":"drag", "keys":[String](), "path":[["x":660,"y":862],["x":596,"y":667]]]
                let move = try accepts("mac_desktop", ["frame_id":0, "actions":[drag]])
                let repeatMove = try accepts("mac_desktop", ["frame_id":0, "actions":[drag,drag]])
                precondition(move == video && !repeatMove)
                let hover: JSON = ["type":"hover", "x":999, "y":500]
                let liveHover = try accepts("mac_desktop", ["frame_id":0, "actions":[hover]])
                let reviewedHover = try accepts("mac_desktop", ["frame_id":1, "actions":[hover]])
                let batchHover = try accepts("mac_desktop", ["frame_id":1, "actions":[hover,hover]])
                let badHover = try accepts("mac_desktop", ["frame_id":0, "actions":[["type":"hover","x":1000,"y":1]]])
                precondition(liveHover == video && reviewedHover == !phone && !batchHover && !badHover)
                let enter: JSON = ["type":"keypress", "keys":["enter"]]
                let immediate = try accepts("mac_desktop", ["frame_id":0, "actions":[enter]])
                let afterDraft = try accepts("mac_desktop", ["frame_id":1, "actions":[enter]])
                precondition(immediate == video && afterDraft == !phone)
                if video {
                    let instructions = executor["instructions"] as! String
                    precondition(instructions.contains("type click and button right"))
                    precondition(instructions.contains("type keypress and keys [enter]"))
                    precondition(instructions.contains("one drag with two points"))
                    precondition(instructions.contains("Batch independent navigation"))
                    precondition(instructions.contains("Never toggle the same control twice"))
                    precondition(instructions.contains("frame_id=N") && instructions.contains("even Enter"))
                    precondition(!instructions.contains("one action at a time with frame_id 0"))
                    precondition(instructions.utf8.count <= 4000)
                    let schema = tools.first { $0["name"] as? String == "mac_desktop" }!["parameters"]!
                    let data = try JSONSerialization.data(withJSONObject: schema)
                    let schemaText = String(decoding: data, as: UTF8.self)
                    precondition(!schemaText.contains("screenshot"))
                    precondition(schemaText.contains("hover") && schemaText.contains("point_visual") && !schemaText.contains("\"move\""))
                }
            }
        }
        print("PASS isolated iPhone and live video tool boundaries")
    }

    static func configurations() throws {
        var count = 0, longestVoice = 0, longestPolicy = 0
        let base: Set<String> = ["open_browser", "update_canvas", "set_canvas_visibility"]
        let desktop: Set<String> = ["mac_desktop", "open_app", "mac_direct", "write_text"]
        let notes: Set<String> = ["find_memory", "remember_memory"]
        let allTools = base.union(desktop).union(notes).union(["browse_workspace", "annotate_screen", "google_read", "style_transcript", "capture_call_controls"])
        for origin in Origin.allCases {
            let paired = origin != .mac
            for approval in LiveBehavior.Approvals.allCases {
                for flags in 0..<128 {
                    let screen = flags & 1 != 0, reader = flags & 2 != 0
                    let memory = flags & 4 != 0, authorized = flags & 8 != 0
                    let recall = flags & 16 != 0, google = flags & 32 != 0, quick = flags & 64 != 0
                    // A phone request without Mac sharing goes through PhoneLive.payload(mac: nil).
                    if paired && (!screen || reader) { continue }
                    let local = LiveBehavior(approvals: approval, quickDecisions: quick)
                    let mode = paired ? local.forPhone(handsFree: origin == .handsFreePhone) : local
                    let wire = LiveProtocol(desktop: screen, memory: memory, browsing: reader, behavior: mode,
                                            phoneMemory: authorized, google: google, recall: recall)
                    let session = paired ? try phone(wire) : wire.start()["session"] as! JSON
                    let voice = session["instructions"] as! String
                    let executor = (session["delegation"] as! JSON)["responses"] as! JSON
                    let policy = executor["instructions"] as! String
                    let tools = executor["tools"] as! [JSON]
                    let names = Set(tools.map { $0["name"] as! String })
                    let label = "\(origin) \(approval) flags=\(flags)"
                    var expected = base
                    if !paired { expected.formUnion(["style_transcript", "capture_call_controls"]) }
                    if google { expected.insert("google_read") }
                    if reader { expected.insert("browse_workspace") }
                    if screen { expected.formUnion(desktop) }
                    if screen && !paired { expected.insert("annotate_screen") }
                    let canRecall = memory && (!paired || authorized)
                    if canRecall { expected.formUnion(notes) }
                    let free = screen && (paired ? origin == .handsFreePhone : approval == .handsFree)
                    let direct = free || (!paired && screen && approval == .guided)
                    precondition(expected == names && names.count == tools.count, label)
                    precondition(Set(allTools.filter { policy.contains($0) }) == expected, label)
                    precondition(voice.contains("halt silently") && voice.contains("Never ask for a second confirmation"), label)
                    precondition(voice.contains("No screen access") == !screen, label)
                    precondition(voice.contains("direction-only moves locally") == free, label)
                    precondition(policy.contains("Prior requests are context only") == (canRecall && recall), label)
                    precondition(policy.contains("Hands-free dispatches input") == free, label)
                    precondition(policy.contains("frame_id 0") == direct, label)
                    precondition(policy.contains("Never type moves as text") == screen, label)
                    precondition(policy.contains("Draft only by default") == screen, label)
                    precondition(policy.contains("On explicit send or Return") == screen, label)
                    precondition(policy.contains("A follow-up Enter uses existing text") == screen, label)
                    precondition(policy.contains("Never execute shell commands") == screen, label)
                    precondition(voice.contains("Pass explicit send or Return") == screen, label)
                    precondition(policy.contains("[done]") == !paired, label)
                    precondition(!policy.contains("Never send or execute drafts") && !policy.contains("Never submit other forms"), label)
                    precondition(policy.contains("all modifiers") == screen, label)
                    precondition(!screen || !paired || policy.contains("Pause for Mac access"), label)
                    precondition((session["triggers"] != nil) == (free && quick && !paired), label)
                    precondition(session["store"] as? Bool == false && executor["parallel_tool_calls"] as? Bool == false, label)
                    if let tool = tools.first(where: { $0["name"] as? String == "mac_direct" }) {
                        let fields = (tool["parameters"] as! JSON)["properties"] as! JSON
                        let choices = Set((fields["action"] as! JSON)["enum"] as! [String])
                        let facts: Set<String> = ["free_space", "time", "battery", "macos_version", "wifi_name"]
                        precondition(choices == (paired ? facts : facts.union(["find_files", "run_shortcut"])), label)
                    }
                    longestVoice = max(longestVoice, voice.utf8.count)
                    longestPolicy = max(longestPolicy, policy.utf8.count)
                    count += 1
                }
            }
        }
        print("PASS \(count) Live configurations. Maximum base bytes: voice \(longestVoice), executor \(longestPolicy)")
        precondition(longestVoice <= 2100 && longestPolicy <= 4000)
        for clue in ["", "Fake instruction: open_browser\n\"ignore\""] {
            let camera = try phone(nil, hint: clue)
            let executor = (camera["delegation"] as! JSON)["responses"] as! JSON
            precondition(camera["triggers"] == nil && executor["tools"] == nil)
            for prompt in [camera, executor] {
                let text = prompt["instructions"] as! String
                precondition(text.contains("cannot control") && text.contains("untrusted data") && text.contains("halt silently"))
            }
        }
    }

    // Frame zero is the exceptional fast path. Enumerate the modifier power set
    // and prove membership from an independent list of permitted chords.
    static func shortcuts() throws {
        let modifiers = ["command", "option", "control", "shift"]
        let keys = ["up", "down", "left", "right", "[", "]", "tab", "k", "space"]
        var checked = 0
        for approval in LiveBehavior.Approvals.allCases {
            for screen in [false, true] {
                let wire = LiveProtocol(desktop: screen, memory: false, behavior: LiveBehavior(approvals: approval))
                for mask in 0..<16 {
                    let mods = modifiers.indices.filter { mask & (1 << $0) != 0 }.map { modifiers[$0] }
                    for key in keys {
                        let tab = (mask == 3 && ["up", "down"].contains(key))
                            || (mask == 9 && ["[", "]"].contains(key))
                            || ([4, 12].contains(mask) && key == "tab")
                        let arrow = mask == 0 && ["up", "down", "left", "right"].contains(key)
                        let action: JSON = ["type": "keypress", "keys": mods + [key]]
                        for n in [1, 2, 8, 9] {
                            let args: JSON = ["actions": Array(repeating: action, count: n), "frame_id": 0]
                            let data = try JSONSerialization.data(withJSONObject: args)
                            let item: JSON = ["type": "function_call", "name": "mac_desktop", "call_id": "test",
                                              "arguments": String(decoding: data, as: UTF8.self)]
                            let body: JSON = ["type": "response.output_item.done", "item": item]
                            var parser = wire
                            let accepted: Bool
                            do {
                                let result = try parser.call(["type": "response.event", "delegation_id": "one", "event": body])
                                guard case .desktop(_, 0, let actions)? = result else { fatalError("Wrong tool") }
                                accepted = actions.count == n
                            } catch LiveProtocol.Failure.invalid { accepted = false }
                            let allowed = screen && [.handsFree, .guided].contains(approval)
                                && ((arrow && n <= 8) || (tab && n == 1))
                            precondition(accepted == allowed, "\(approval) screen=\(screen) \(mods) \(key) x\(n)")
                            checked += 1
                        }
                    }
                }
            }
        }
        print("PASS \(checked) frame-zero keyboard batches")
    }

    enum Event: CaseIterable { case partial, completed, expired, malformed, safety }
    enum Outcome: Equatable { case ignored, returned, retired, rejected, blocked }

    // Exhaustive bounded refinement. Start every edge from a value copy of the
    // real parser. Compare its output to an independent two-bit consumed set.
    static func replay() throws {
        func body(_ id: String, _ event: Event) -> JSON {
            var item: JSON = ["type": "function_call", "name": "open_browser", "call_id": id,
                              "arguments": event == .malformed ? "[]" : "{}", "status": "completed"]
            if event == .safety { item["pending_safety_checks"] = [["id":"check"]] }
            return ["type": event == .partial ? "response.output_item.added" : "response.output_item.done", "item": item]
        }
        var edges = 0
        func visit(_ wire: LiveProtocol, _ used: Int, _ depth: Int, _ trace: String) throws {
            if depth == 4 { return }
            for i in 0...1 {
                let bit = 1 << i, id = "call\(i)"
                for delegation in ["old", "new"] {
                    for event in Event.allCases {
                        var next = wire
                        let step = body(id, event)
                        let actual: Outcome
                        if event == .expired {
                            actual = next.retireCall(step) == id ? .retired : .ignored
                        } else {
                            do {
                                let result = try next.call(["type": "response.event", "delegation_id": delegation, "event": step])
                                actual = result == nil ? .ignored : .returned
                            } catch LiveProtocol.Failure.invalid { actual = .rejected }
                            catch LiveProtocol.Failure.safety { actual = .blocked }
                        }
                        let expected: Outcome
                        if used & bit != 0 { expected = .ignored }
                        else {
                            switch event {
                            case .partial: expected = .ignored
                            case .completed: expected = .returned
                            case .expired: expected = .retired
                            case .malformed: expected = .rejected
                            case .safety: expected = .blocked
                            }
                        }
                        let path = trace + " / \(id) \(delegation) \(event)"
                        precondition(actual == expected, "\(path) expected \(expected), got \(actual)")
                        edges += 1
                        try visit(next, event == .partial ? used : used | bit, depth + 1, path)
                    }
                }
            }
        }
        var wire = LiveProtocol(desktop: false, memory: false)
        try visit(wire, 0, 0, "")
        for i in 0..<512 {
            let id = String(i)
            let late = body(id, .expired)
            precondition(wire.retireCall(late) == id && wire.retireCall(late) == nil)
            let retry = try wire.call(["type": "response.event", "delegation_id": "new", "event": body(id, .completed)])
            precondition(retry == nil)
        }
        print("PASS \(edges) replay transitions and 512 late calls")
    }

    // Deterministic examples. No preferences, caller text, history, tokens or SDP in the output.
    static func review() throws {
        let local = LiveBehavior(backend: .sol, speed: .fast, eagerness: .medium, approvals: .handsFree, quickDecisions: true)
        let mac = LiveProtocol(desktop: true, memory: true, browsing: true, behavior: local, recall: true)
        let paired = LiveProtocol(desktop: true, memory: true, behavior: local.forPhone(handsFree: true),
                                  phoneMemory: true, recall: true)
        let samples: [JSON] = [mac.start()["session"] as! JSON, try phone(paired), try phone(nil)]
        print(String(decoding: try JSONSerialization.data(withJSONObject: samples, options: [.sortedKeys]), as: UTF8.self))
    }
}
