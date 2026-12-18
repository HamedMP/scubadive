import Foundation

// Offline checks only. The audio and desktop fixtures use synthetic samples
// and display geometry. No session, media device or saved memory is opened.
@main @MainActor struct LiveSmoke {
    typealias JSON = LiveProtocol.JSON
    private struct Failure: Error, CustomStringConvertible {
        let description: String
        init(_ text: String) { description = text }
    }

    private enum FakeKeychain: LiveKeyStore {
        static var presence: LiveKeychain.Presence = .missing
        static var secret: String?
        static var writes = 0
        static var reads = 0
        static func save(_ value: String) {
            writes += 1
            secret = value
            presence = .saved
        }
        static func load() throws -> String {
            reads += 1
            guard presence == .saved, let secret else { throw Failure("Keychain unavailable") }
            return secret
        }
        static func forget() {
            presence = .missing
            secret = nil
        }
    }

    private static func checkKeychain() throws {
        let first = LiveAccess(store: FakeKeychain.self)
        first.save("  ")
        try check(!first.ready && FakeKeychain.writes == 0, "Blank key rejected")
        first.save(" synthetic ")
        first.save("replacement")
        var revoked = false
        let reopened = LiveAccess(store: FakeKeychain.self) { revoked = true }
        try check(reopened.ready && FakeKeychain.reads == 0, "Opening Settings only checks presence")
        try check(reopened.takeKey() == "synthetic" && reopened.takeKey() == "synthetic", "Reuse across calls")
        FakeKeychain.presence = .unavailable
        reopened.refresh()
        reopened.save("replacement")
        try check(!reopened.ready && FakeKeychain.writes == 1, "Locked key stays protected")
        FakeKeychain.presence = .saved
        reopened.refresh()
        reopened.forget()
        try check(revoked && !reopened.ready && FakeKeychain.secret == nil, "Forget also revokes phone grant")
    }

    static func main() throws {
        try checkKeychain()
        let screen = CGRect(x: 0, y: 0, width: 1800, height: 1169)
        let notch = NotchLayout(screen: screen, inset: 38,
            left: CGRect(x: 0, y: 1131, width: 790, height: 38),
            right: CGRect(x: 1010, y: 1131, width: 790, height: 38))
        try check(notch?.frame(expanded: false) == CGRect(x: 742, y: 1131, width: 316, height: 38), "Notch fit")
        try check(notch?.contains(CGPoint(x: 900, y: 1169), expanded: false) == true, "Camera hover")
        try check(notch?.contains(CGPoint(x: 720, y: 1060), expanded: true) == true, "Expanded controls")
        try check(notch?.contains(CGPoint(x: 720, y: 1060), expanded: false) == false, "Collapsed controls")
        try check(NotchLayout(screen: screen, inset: 0, left: nil, right: nil) == nil, "External monitor")
        let sizes = try ["", "a=max-message-size:0", "v=0\r\na=max-message-size:32768\r\n"].map(LiveProtocol.messageLimit)
        precondition(sizes == [65536, 262144, 32768])
        precondition((try? LiveProtocol.messageLimit("a=max-message-size:400")) == nil)
        let offer = "v=0\r\nm=audio 9\r\nm=application 9\r\na=setup:actpass\r\na=fingerprint:sha-256 00"
        let payload = try PhoneLive.payload(["sdp": offer, "hint": "test"])
        let body = try JSONSerialization.jsonObject(with: payload) as? JSON
        let config = body?["session"] as? JSON
        let channel = (config?["client"] as? JSON)?["data_channel"] as? JSON
        try check(channel?["allowed_client_events"] as? [String] == ["session.close"], "Phone permissions")
        try check(config?["store"] as? Bool == false, "Phone storage")
        try check((try? PhoneLive.payload(["sdp": offer, "hint": "", "model": "override"])) == nil, "Host config injection")
        try check((try? PhoneLive.payload(["sdp": offer, "hint": String(repeating: "界", count: 101)])) == nil, "Phone hint budget")
        let authorization = PhoneLive(port: 54321)
        authorization.arm("test-only")
        try check(authorization.armed, "Local approval")
        let offerBody = ["sdp": offer, "hint": ""]
        let request = authorization.consume(offerBody)
        try check(request?.url?.absoluteString == "https://api.openai.com/v1/live/sessions" &&
                  request?.value(forHTTPHeaderField: "Authorization") == "Bearer test-only", "Mac broker destination")
        try check(!authorization.armed && authorization.consume(offerBody) == nil, "Blocked phone retry")
        authorization.arm("test-only")
        authorization.cancel()
        try check(!authorization.armed, "Local revocation")
        guard let typed = LiveProtocol.typed("  Open my browser  "),
              JSONSerialization.isValidJSONObject(typed),
              typed["type"] as? String == "response.item.create",
              let item = typed["item"] as? JSON, item["role"] as? String == "user",
              item["type"] as? String == "message",
              let part = (item["content"] as? [JSON])?.first,
              part["type"] as? String == "input_text", part["text"] as? String == "Open my browser",
              LiveProtocol.typed("  ") == nil, LiveProtocol.typed(String(repeating: "a", count: 2049)) == nil
        else { throw Failure("Invalid typed request") }
        try LiveCanvas.selfTest()
        try LiveBrowser.selfTest()
        try LiveAudio.selfTest()
        try LiveDesktop.selfTest()
        try memory()
        try configuration()
        try calls()
        try limits()
        try results()
        print("PASS Live audio conversion, desktop validation, location memory and protocol")
    }

    private static func check(_ condition: Bool, _ label: String) throws {
        if !condition { throw Failure(label) }
    }

    private static func memory() throws {
        let boundary = String(repeating: "é", count: 80)
        try check(LiveMemory.valid(boundary) && !LiveMemory.valid(boundary + "x"), "Location UTF-8 limit")
        for invalid in ["", " ", " padded", "trailing ", "line\nbreak", "a\tb", "SK-fixture"] {
            try check(!LiveMemory.valid(invalid), "Invalid location accepted")
        }

        var saved = LiveMemory(["", "reports", "Reports", "Keys on shelf"])
        try check(saved.notes == ["reports", "Keys on shelf"], "Saved note normalization")
        saved.add("REPORTS")
        saved.add("a\u{0}b")
        try check(saved.notes == ["REPORTS", "Keys on shelf"], "Case-insensitive replacement")
        saved.remove("Keys on shelf")
        try check(saved.notes == ["REPORTS"], "Forget location")

        var notes = LiveMemory()
        for index in 0..<10 { notes.add("Reports folder " + String(index)) }
        try check(notes.notes.count == 8 && notes.notes.last == "Reports folder 2", "Eight-note cap")
        try check(notes.lookup("where is my").isEmpty, "Unrelated lookup")
        notes.add("Annual reports in Numbers")
        let first = notes.lookup("Where are my annual reports?")
        let second = notes.lookup("reports")
        try check(first == ["Annual reports in Numbers", "Reports folder 9"], "Rank and two-note cap")
        try check(second.count == 2 && Set(first + second).count == 4, "No repeated notes")
        try check(notes.lookup("reports").isEmpty, "Four-note session cap")
        var next = LiveMemory(notes.notes)
        try check(next.lookup("reports") == first, "A new session gets a new budget")
    }

    private static func configuration() throws {
        for desktop in [false, true] {
            for memory in [false, true] {
                let wire = LiveProtocol(desktop: desktop, memory: memory)
                let start = wire.start()
                guard JSONSerialization.isValidJSONObject(start),
                      start["type"] as? String == "session.start",
                      let id = start["event_id"] as? String, UUID(uuidString: id) != nil,
                      let session = start["session"] as? JSON,
                      session["model"] as? String == "gpt-live-1.2",
                      session["store"] as? Bool == false,
                      let delegation = session["delegation"] as? JSON,
                      delegation["type"] as? String == "responses",
                      let backend = delegation["responses"] as? JSON,
                      backend["model"] as? String == "gpt-6-luna"
                else { throw Failure("Invalid startup envelope") }
                if !desktop {
                    let audio = session["audio"] as? JSON
                    let format = audio?["format"] as? JSON
                    try check(format?["rate"] as? Int == 24000 && format?["type"] as? String == "audio/pcm",
                              "Voice-only audio format")
                }
                let tools = backend["tools"] as? [JSON] ?? []
                let computers = tools.filter { $0["type"] as? String == "computer" }
                let functions = tools.filter { $0["type"] as? String == "function" }
                try check(computers.count == (desktop ? 1 : 0), "Desktop opt-in")
                try check(functions.count == (memory ? 4 : 2), "Memory opt-in")
                try check(tools.count == functions.count + computers.count, "Unexpected tool")
                if !tools.isEmpty {
                    try check(backend["parallel_tool_calls"] as? Bool == false, "Parallel tools enabled")
                }
                if memory {
                    let names = functions.compactMap { $0["name"] as? String }.sorted()
                    try check(names == ["find_location", "open_browser", "remember_location", "update_canvas"], "Memory tools")
                    for function in functions {
                        let schema = function["parameters"] as? JSON
                        try check(function["strict"] as? Bool == true &&
                                  schema?["additionalProperties"] as? Bool == false, "Loose function schema")
                    }
                }
            }
        }
    }

    private static func envelope(_ item: JSON, delegation: String = "d",
                                 type: String = "response.output_item.done") -> JSON {
        let event: JSON = ["type": type, "item": item]
        return ["type": "response.event", "delegation_id": delegation, "event": event]
    }

    private static func desktop(_ id: String) -> JSON {
        ["type": "computer_call", "call_id": id, "status": "completed",
         "actions": [["type": "screenshot"]], "pending_safety_checks": [JSON]()]
    }

    private static func location(_ id: String, _ name: String = "find_location") -> JSON {
        ["type": "function_call", "call_id": id, "name": name, "arguments": #"{"text":"reports"}"#]
    }

    private static func reject(_ item: JSON, desktop: Bool = true, memory: Bool = true,
                               delegation: String = "d", expected: LiveProtocol.Failure = .invalid) throws {
        var wire = LiveProtocol(desktop: desktop, memory: memory)
        do {
            _ = try wire.call(envelope(item, delegation: delegation))
            throw Failure("Unsafe call accepted")
        } catch let reason as LiveProtocol.Failure {
            try check(reason == expected, "Wrong rejection reason")
        }
    }

    private static func calls() throws {
        var wire = LiveProtocol(desktop: true, memory: true)
        let shot = desktop("shot")
        guard case nil = try wire.call(envelope(shot, type: "response.output_item.added")),
              case .desktop("shot", let actions)? = try wire.call(envelope(shot)),
              actions.count == 1, actions.first?["type"] as? String == "screenshot",
              case nil = try wire.call(envelope(shot, delegation: "other")),
              case .find("find", "reports")? = try wire.call(envelope(location("find"))),
              case .remember("save", "reports")? = try wire.call(envelope(location("save", "remember_location")))
        else { throw Failure("Call routing, finality or replay detection") }

        var voice = LiveProtocol(desktop: false, memory: false)
        let open: JSON = ["type": "function_call", "name": "open_browser", "arguments": "{}", "call_id": "browser"]
        let page: JSON = ["type": "function_call", "name": "browse_workspace", "arguments": "{}", "call_id": "page"]
        let note: JSON = ["type": "function_call", "name": "update_canvas", "call_id": "canvas",
                          "arguments": #"{"title":"Today","text":"","style":"checklist","items":["Plan"],"drawing":[]}"#]
        guard case .openBrowser("browser")? = try voice.call(envelope(open)),
              case nil = try voice.call(envelope(open)),
              case .canvas("canvas", let canvas)? = try voice.call(envelope(note)),
              canvas.items == ["Plan"] else { throw Failure("Screen-free actions") }
        try reject(page)
        try reject(open.merging(["arguments": #"{"url":"file:///bad"}"#]) { _, new in new })
        try reject(shot, delegation: "")
        try reject(shot, desktop: false)
        try reject(location("x"), memory: false)
        try reject(location("x", "execute"))
        try reject(location(""))
        try reject(desktop(String(repeating: "x", count: 257)))
        var invalid = shot
        invalid["status"] = "in_progress"
        try reject(invalid)
        invalid = shot
        invalid["pending_safety_checks"] = [["id": "review"]]
        try reject(invalid, expected: .safety)
        invalid["pending_safety_checks"] = false
        try reject(invalid, expected: .safety)
        invalid = shot
        invalid["actions"] = [JSON]()
        try reject(invalid)
        invalid["actions"] = Array(repeating: ["type": "screenshot"], count: 9)
        try reject(invalid)
        for args in [#"{"text":"reports","extra":true}"#, #"{"text":123}"#,
                     #"{"text":"SK-fixture"}"#, #"{"text":"hello\nworld"}"#,
                     String(repeating: " ", count: 1025)] {
            var item = location("bad")
            item["arguments"] = args
            try reject(item)
        }
    }

    private static func limits() throws {
        for screen in [true, false] {
            var wire = LiveProtocol(desktop: screen, memory: !screen)
            let limit = screen ? 12 : 24
            for index in 0...limit {
                let item = screen ? desktop(String(index)) : location(String(index))
                do {
                    if case nil = try wire.call(envelope(item)) { throw Failure("Ignored valid call") }
                    try check(index < limit, "Call budget exceeded")
                } catch LiveProtocol.Failure.limit {
                    try check(index == limit, "Call budget exhausted too early")
                }
            }
        }
    }

    private static func results() throws {
        let bytes = Data([0xff, 0xd8, 0xff, 0xd9])
        let image = LiveProtocol.result("visual", jpeg: bytes)
        let note = "Reports → \"Recents\""
        let function = try LiveProtocol.result("lookup", fields: ["locations": [note]])
        guard JSONSerialization.isValidJSONObject(image), JSONSerialization.isValidJSONObject(function),
              image["type"] as? String == "response.item.create",
              function["type"] as? String == "response.item.create",
              let imageID = image["event_id"] as? String, let functionID = function["event_id"] as? String,
              imageID != functionID,
              let visual = image["item"] as? JSON, visual["call_id"] as? String == "visual",
              visual["type"] as? String == "computer_call_output",
              let screen = visual["output"] as? JSON, screen["type"] as? String == "computer_screenshot", screen.count == 2,
              screen["image_url"] as? String == "data:image/jpeg;base64," + bytes.base64EncodedString(),
              let lookup = function["item"] as? JSON, lookup["call_id"] as? String == "lookup",
              lookup["type"] as? String == "function_call_output",
              let output = lookup["output"] as? String,
              let fields = try JSONSerialization.jsonObject(with: Data(output.utf8)) as? JSON,
              fields["locations"] as? [String] == [note] else { throw Failure("Result serialization") }
    }
}
