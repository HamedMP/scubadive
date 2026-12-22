import AppKit
import CryptoKit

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

    private static func checkHistory() throws {
        let suite = "dev.scubadive.tests." + UUID().uuidString
        let dir = FileManager.default.temporaryDirectory.appendingPathComponent(suite)
        let defaults = UserDefaults(suiteName: suite)!
        defer {
            defaults.removePersistentDomain(forName: suite)
            try? FileManager.default.removeItem(at: dir)
        }
        let key = SymmetricKey(size: .bits256)
        func reopen() -> LiveHistory {
            LiveHistory(directory: dir, defaults: defaults, keyProvider: { _ in key })
        }
        let h = reopen()
        h.start(screen: true)
        h.connected()
        h.app("Example Editor")
        h.app("Example Editor")
        let first: JSON = ["event_id":"a", "start_ms": 10, "end_ms": 20, "delta":"Repeat"]
        h.transcript(.user, event: first)
        h.transcript(.assistant, event:["start_ms": 11, "end_ms": 21, "delta":"I "])
        h.transcript(.user, event: first)
        h.transcript(.user, event:["start_ms": 20, "end_ms": 40, "delta":" repeat"])
        h.transcript(.assistant, event:["start_ms": 21, "end_ms": 34, "delta":"heard you"])
        h.transcript(.user, event:["start_ms": 1640, "end_ms": 1680, "delta":"Next"])
        h.transcript(.user, event:["start_ms": 3_720_000, "end_ms": 3_720_030, "delta":"Still"])
        h.transcript(.user, event:["start_ms": 3_720_030, "end_ms": 3_720_090, "delta":" here"])
        h.add(.action, "Insert")
        h.add(.approval, "Approved")
        h.add(.result, "Verified")
        h.add(.error, "sk-test-syntheticsecret")
        h.diagnostic("First frame")
        for _ in 0..<610 { h.diagnostic("Frame encoding · 8 ms") }
        h.clear()
        try check(h.sessions.count == 1, "Cannot erase active call")
        try check(h.recallCandidates().isEmpty, "Do not recall an active session")
        let crashed = reopen()
        try check(crashed.sessions.first?.outcome == "Interrupted", "Interrupted session recovery")
        h.finish("")
        let saved = reopen()
        guard let call = saved.sessions.first, call.ended != nil else { throw Failure("No history saved") }
        let transcript = call.events.filter { $0.kind == .user || $0.kind == .assistant }.map(\.text)
        try check(transcript == ["Repeat repeat", "I heard you", "Next", "Still here"], "Overlapping transcript, duplicate IDs and pauses")
        try check(saved.recallCandidates() == ["Repeat repeat"], "Recall only prior eligible caller turns")
        try check(saved.recallCandidates(now: Date().addingTimeInterval(31 * 86400)).isEmpty, "Recall expiry")
        let report = saved.diagnostics(for: call)
        try check(report.contains("First frame") && !report.contains("Repeat") && !report.contains("Example Editor") &&
            !call.events.contains { $0.text.contains("syntheticsecret") } &&
            call.events.filter { $0.kind == .app }.count == 1, "Diagnostic isolation and app changes")
        let file = dir.appendingPathComponent(call.id.uuidString + ".scuba")
        let bytes = try Data(contentsOf: file)
        try check(bytes.range(of: Data("Repeat repeat".utf8)) == nil, "Encrypted transcript")
        var damaged = bytes
        damaged[0] ^= 1
        try damaged.write(to: file)
        let unreadable = reopen()
        try check(unreadable.sessions.isEmpty && !unreadable.errorMessage.isEmpty, "Reject damaged history")
        saved.delete(call.id)
        try check(reopen().sessions.isEmpty, "Delete history")
        saved.start(screen: true)
        saved.app("Test Browser")
        saved.add(.user, "Next tab")
        saved.add(.user, "You need to use Command option up or command option down")
        saved.add(.assistant, "Use control tab")
        saved.add(.user, "I prefer concise replies.")
        saved.add(.user, "I prefer secret API keys.")
        saved.finish("")
        let lessons = LiveHistory.lessons(reopen().sessions[0])
        try check(lessons == ["Test Browser tabs · ⌥⌘↓ next, ⌥⌘↑ previous", "I prefer concise replies."], "Caller-only learning")
        try check(LiveHistory.TabShortcut.correction("Don't use Command option down") == nil, "Negated preference")
        saved.clear()
        saved.start(screen:true, phone:true)
        saved.finish("Network error")
        let phone = reopen()
        try check(phone.sessions.first?.mode == "iPhone + Mac screen", "Phone session")
        phone.clear()
        phone.enabled = false
        let disabled = reopen()
        disabled.start(screen:false)
        disabled.add(.user,"Do not store")
        disabled.finish("")
        try check(reopen().sessions.isEmpty, "Disabled history")
        let failure = LiveProtocol.failure(["code":"invalid_request_error","param":"item.output",
                                            "message":"Rejected data:image/png;base64,abc"], after:"response.item.create")
        try check(failure.summary.contains("item.output") && !failure.summary.contains("base64"), "Safe failure report")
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

    private static func checkPhoneControl(_ offer: String) throws {
        let suite = "dev.scubadive.smoke." + UUID().uuidString
        guard let defaults = UserDefaults(suiteName: suite) else { throw Failure("No test defaults") }
        defer { defaults.removePersistentDomain(forName: suite) }
        let secret = String(repeating: "0123456789abcdef", count: 4)
        let now: TimeInterval = 1777777777
        let video = offer + "\r\nm=video 9 UDP/TLS/RTP/SAVPF 96\r\na=rtpmap:96 H264/90000\r\na=sendonly\r\n"
        let signed = ["sdp": video, "hint": "Scubadive simulator ✓", "ts": "1777777777",
                      "mode": "mac", "mac": "94de4a2c7d79e4d97f530ad12920fc440f4f7ba570be8e838e0fed894cbcc6f1"]
        var reads = 0
        var available = false
        let grant = PhoneLive(port: 54321, defaults: defaults) {
            reads += 1
            guard available else { throw Failure("Locked") }
            return "test-only"
        }
        grant.macSession = { LiveProtocol.phoneConfiguration(behavior: LiveBehavior().forPhone(handsFree: $0)) }
        grant.macAttach = { _, _ in true }
        grant.macControl = { _ in ["status": 204] }
        grant.macDisconnect = {}
        grant.trustedKey = { secret }
        grant.active = { true }
        try check(grant.consume(signed, now: now) == nil, "Control defaults off")
        defaults.set(true, forKey: PhoneLive.automaticPreference)
        grant.active = { false }
        try check(grant.consume(signed, now: now) == nil, "Inactive Mac")
        grant.active = { true }
        grant.trustedKey = { nil }
        grant.arm("camera-only")
        try check(grant.consume(signed, now: now) == nil, "Session-only pairing")
        grant.trustedKey = { secret }
        var invalid = signed
        invalid["mac"] = "2e9c827a177ebeafcd5c31bc00ef59297cfde0409f1b7630be4b5d04f99cf0d3"
        try check(grant.consume(invalid, now: now) == nil, "Phone signature cannot authorize Mac")
        grant.cancel()
        invalid["mode"] = nil
        try check(grant.consume(invalid, now: now) == nil, "Phone camera still requires approval")
        invalid = signed
        invalid["sdp"] = offer
        invalid["mac"] = "e0724f30272093c6b20c4bf89166dc2cee6479951e886b095a9f22c01532d1b1"
        try check(grant.consume(invalid, now: now) == nil, "Control requires H264")
        invalid = signed
        invalid["hint"] = "modified"
        try check(grant.consume(invalid, now: now) == nil, "Tampering rejected")
        try check(grant.consume(signed, now: now + 31) == nil && grant.consume(signed, now: now - 6) == nil && reads == 0,
                  "Reject stale and future requests before reading keys")
        try check(grant.consume(signed, now: now) == nil && reads == 1, "Unavailable Keychain")
        available = true
        guard let request = grant.consume(signed, now: now), let data = request.httpBody,
              let object = try JSONSerialization.jsonObject(with: data) as? JSON,
              let session = object["session"] as? JSON, session["model"] as? String == "gpt-live-1.2",
              let delegation = session["delegation"] as? JSON, let backend = delegation["responses"] as? JSON,
              let tools = backend["tools"] as? [JSON],
              tools.allSatisfy({ $0["type"] as? String == "function" }),
              tools.filter({ $0["name"] as? String == "mac_desktop" }).count == 1,
              (session["audio"] as? JSON)?["format"] == nil,
              let client = session["client"] as? JSON, let channel = client["data_channel"] as? JSON,
              channel["allowed_client_events"] as? [String] == ["session.close"],
              request.value(forHTTPHeaderField: "Authorization") == "Bearer test-only",
              !String(decoding: data, as: UTF8.self).contains(signed["mac"]!) else { throw Failure("Control grant") }
        grant.disconnect()
        try check(grant.consume(signed, now: now + 1) == nil && reads == 2, "Replay after reconnect")
        var later = signed
        later["ts"] = "1777777822"
        later["mac"] = "40731199b2ac1bf5df6737bc14f5b9eca805792e233c8d48579a6a37144e57de"
        try check(grant.consume(later, now: now + 42) == nil && grant.consume(later, now: now + 45) != nil,
                  "Cooldown applies to new signatures")
        var remote = signed
        remote["mode"] = "macHandsFree"
        remote["ts"] = "1777777867"
        let message = "scubadive.live.mac.hands-free.v1\n1777777867\n\(video.utf8.count)\n\(video)Scubadive simulator ✓"
        let tag = HMAC<SHA256>.authenticationCode(for: Data(message.utf8), using: SymmetricKey(data: Data(secret.utf8)))
        remote["mac"] = tag.map { String(format: "%02x", $0) }.joined()
        let when = now + 90
        try check(grant.consume(remote, now: when) == nil, "Signed phone cannot self-authorize Hands-free")
        defaults.set(PhoneLive.pairID("different-phone"), forKey: PhoneLive.handsFreePreference)
        try check(grant.consume(remote, now: when) == nil, "Other phone cannot inherit grant")
        defaults.set(PhoneLive.pairID(secret), forKey: PhoneLive.handsFreePreference)
        var changed = remote
        changed["mode"] = "mac"
        try check(grant.consume(changed, now: when) == nil, "Mode is signed")
        guard let data = grant.consume(remote, now: when)?.httpBody,
              String(decoding: data, as: UTF8.self).contains("Hands-free dispatches input")
        else { throw Failure("Explicit Hands-free phone grant") }
        try check(grant.consume(remote, now: when + 1) == nil, "Hands-free replay blocked")
    }

    static func main() throws {
        try checkKeychain()
        for line in ["Understood.", "Will do.", "Move it, got it.", "Got it—opening your browser.", "Working…", "Checking.", "[done]", "On it.", "Playing e4.", "Opening Chess.com.",
                     "Going ahead.", "Trying again.", "All right.", "Checking the account details.", "Continuing from the visible board.",
                     "Switching back to chess now.", "Showing the application switcher.", "Sending that prompt to the right pane."] {
            try check(LiveProtocol.visibleReply(line).isEmpty && LiveProtocol.visibleReply(line, streaming: true).isEmpty,
                      "Unexpected progress line: " + line)
        }
        for line in ["Go", "On", "Playing e4 controls d5.", "Opening Notes failed.", "Checking failed.", "Sending failed.", "Opening denied.",
                     "No payment was processed.", "The transfer failed.", "The payment wasn’t saved.", "Did the payment go through?",
                     "I couldn’t send it.", "Which tab?", "Done. Should I close it?", "Your next move is c3."] {
            try check(LiveProtocol.visibleReply(line) == line && LiveProtocol.visibleReply(line, streaming: true) == line,
                      "Lost a reply: " + line)
        }
        print("PASS quiet captions preserve answers, errors and questions")
        for line in ["The payment was processed successfully.", "The payment is processing now.", "I saved the card limit.",
                     "I paid the invoice.", "Your transfer went through. Anything else?"] {
            try check(LiveProtocol.visibleReply(line).contains("can’t verify") &&
                      LiveProtocol.visibleReply(line, streaming: true).contains("can’t verify"), "Unsupported transaction claim")
        }
        try check(LiveProtocol.requiresTerminal("Check the weather from my terminal.") &&
                  !LiveProtocol.requiresTerminal("Open Terminal") && !LiveProtocol.requiresTerminal("Don’t use the shell") &&
                  !LiveProtocol.requiresTerminal("Write 'use the terminal' here"), "Caller-specified method")
        try check(LiveProtocol.sideband("live_123")?.path == "/v1/live/sessions/live_123/attach", "Control connection")
        try check(LiveProtocol.sideband("../other") == nil && LiveProtocol.sideband("a?b") == nil, "Reject malformed session identifiers")
        let screen = CGRect(x: 0, y: 0, width: 1800, height: 1169)
        let notch = NotchLayout(screen: screen, inset: 38,
            left: CGRect(x: 0, y: 1131, width: 790, height: 38),
            right: CGRect(x: 1010, y: 1131, width: 790, height: 38))
        try check(notch?.frame(expanded: false) == CGRect(x: 750, y: 1131, width: 300, height: 38), "Notch fit")
        try check(notch?.frame(expanded: true) == CGRect(x: 716, y: 1063, width: 368, height: 106), "Expanded notch")
        try check(notch?.contains(CGPoint(x: 744, y: 1152), expanded: false) == false, "Free menu space")
        try check(notch?.contains(CGPoint(x: 1040, y: 1152), expanded: false) == true, "Launcher wing")
        try check(notch?.contains(CGPoint(x: 1040, y: 1169.5), expanded: true) == false, "Adjacent display")
        try check(notch?.contains(CGPoint(x: 900, y: 1169), expanded: false) == true, "Camera hover")
        try check(notch?.contains(CGPoint(x: 720, y: 1060), expanded: true) == true, "Expanded controls")
        try check(notch?.contains(CGPoint(x: 720, y: 1060), expanded: false) == false, "Collapsed controls")
        try check(NotchLayout(screen: screen, inset: 0, left: nil, right: nil) == nil, "External monitor")
        let canvas = NSBitmapImageRep(bitmapDataPlanes: nil, pixelsWide: 200, pixelsHigh: 100,
            bitsPerSample: 8, samplesPerPixel: 4, hasAlpha: true, isPlanar: false, colorSpaceName: .deviceRGB,
            bytesPerRow: 0, bitsPerPixel: 0)!
        let source = NSImage(cgImage: canvas.cgImage!, size: canvas.size)
        let marked = LiveDesktop.Preview(image: source, points: [CGPoint(x: 0.1, y: 0.9), nil],
                                         labels: "test", expires: .now.advanced(by: .seconds(20)))
        guard let jpeg = marked.markedJPEG(), let result = NSBitmapImageRep(data: jpeg),
              result.pixelsWide == 200, result.pixelsHigh == 100 else { throw Failure("Marked phone preview") }
        let sizes = try ["", "a=max-message-size:0", "v=0\r\na=max-message-size:32768\r\n"].map(LiveProtocol.messageLimit)
        precondition(sizes == [65536, 262144, 32768])
        precondition((try? LiveProtocol.messageLimit("a=max-message-size:400")) == nil)
        let offer = "v=0\r\nm=audio 9\r\nm=application 9\r\na=setup:actpass\r\na=fingerprint:sha-256 00"
        try checkPhoneControl(offer)
        let payload = try PhoneLive.payload(["sdp": offer, "hint": "test"])
        let body = try JSONSerialization.jsonObject(with: payload) as? JSON
        let config = body?["session"] as? JSON
        let channel = (config?["client"] as? JSON)?["data_channel"] as? JSON
        try check(channel?["allowed_client_events"] as? [String] == ["session.close"], "Phone permissions")
        try check(config?["store"] as? Bool == false, "Phone storage")
        let cameraBackend = (config?["delegation"] as? JSON)?["responses"] as? JSON
        try check(cameraBackend != nil && cameraBackend?["tools"] == nil, "Camera-only calls cannot control the Mac")
        try check((try? PhoneLive.payload(["sdp": offer, "hint": "", "model": "override"])) == nil, "Host config injection")
        try check((try? PhoneLive.payload(["sdp": offer, "hint": String(repeating: "界", count: 101)])) == nil, "Phone hint budget")
        let authorization = PhoneLive(port: 54321)
        authorization.active = { true }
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
        for (w, h) in [(1800, 1169), (3840, 2160), (2000, 2000), (1024, 2048), (601, 479)] {
            let size = LiveVideo.size(width: w, height: h)
            try check((size.width + 15) / 16 * ((size.height + 15) / 16) <= 3600, "Level 3.1 budget")
            try check(size.width % 2 == 0 && size.height % 2 == 0 && size.width <= w && size.height <= h, "NV12 size")
        }
        let start = ContinuousClock.now
        var startup = LiveVideo.Startup()
        try check(!startup.shouldRestart(submitted: 0, sent: 0, now: start), "no capture yet")
        let first = start + .seconds(3)
        try check(!startup.shouldRestart(submitted: 1, sent: 0, now: first), "slow first capture")
        try check(!startup.shouldRestart(submitted: 4, sent: 0, now: first + .seconds(1)), "encoder warming")
        try check(startup.shouldRestart(submitted: 4, sent: 0, now: first + .milliseconds(1200)), "four frames stuck at startup")
        try check(!startup.shouldRestart(submitted: 4, sent: 1, now: first + .seconds(2)), "first frame sent")
        var progress = LiveVideo.Progress()
        try check(!progress.stalled(submitted: 4, sent: 3, now: start), "sender started")
        try check(!progress.stalled(submitted: 4, sent: 3, now: start + .seconds(20)), "unchanged display")
        try check(progress.stalled(submitted: 44, sent: 3, now: start + .seconds(31)), "frozen sender")
        try LiveCanvas.selfTest()
        try canvasVectors()
        try LiveAnnotation.selfTest()
        try LiveBrowser.selfTest()
        try LiveAudio.selfTest()
        try LiveDesktop.selfTest()
        try LiveWriting.selfTest()
        try NotchLayout.selfTest()
        try checkHistory()
        let privacy = ScreenPrivacy(apps: ["org.example.Hidden": "Hidden"])
        try check(privacy.blocked("org.example.hidden") && privacy.blocked("org.example.Hidden.Renderer")
            && privacy.blocked(nil) && privacy.blocked("") && !privacy.blocked("org.example.HiddenOther")
            && !ScreenPrivacy(apps: [:]).blocked(nil), "App screen privacy scope")
        try memory()
        try configuration()
        try calls()
        try limits()
        let open = LiveCallTimer.unlimited
        try check(open.seconds == nil && open.readout(elapsed: 601) == "10:01"
            && open.readout(elapsed: 7_205) == "2:00:05", "Long calls count up past ten minutes")
        for option in [LiveCallTimer.ten, .thirty, .hour] {
            let duration = option.rawValue * 60
            try check(option.seconds == duration && option.readout(elapsed: duration - 1) == "0:01 left"
                && option.readout(elapsed: duration + 1) == "0:00 left", "Optional auto-end timer")
        }
        try results()
        print("PASS Live audio conversion, desktop validation, task memory and protocol")
    }

    private static func canvasVectors() throws {
        let input = try String(contentsOfFile: "tests/fixtures/green-tree.json", encoding: .utf8)
        let tree = try LiveCanvas.parse(input).composed(over: nil)
        let data = try JSONSerialization.data(withJSONObject: tree.phoneDocument)
        let copy = try LiveCanvas.parse(String(decoding: data, as: UTF8.self))
        let svg = tree.svg(strokes: [])
        try check(tree == copy && tree.drawing.count == 12 && svg.contains("fill=\"#008000\"")
                  && svg.contains("#71CF54") && svg.contains("<path"), "Green tree round trip")
        try check(CanvasPaint(rawValue: "#3dF")?.svg == "#33DDFF"
                  && CanvasPaint(rawValue: "ForestGreen")?.svg == "#228B22", "Canvas colors")
        let detail = """
        {"title":"Green tree","text":"","style":"numbered","items":[],"append":true,
         "drawing":[{"kind":"path","color":"#3df","fill":"none","width":0.2,"d":"M1 1h3v2l2 2 3 1z"}]}
        """
        let layer = try LiveCanvas.parse(detail)
        let result = try layer.composed(over: tree)
        try check(result.drawing == tree.drawing + layer.drawing && !result.append &&
                  (try? layer.composed(over: nil)) == nil && (try? layer.composed(over: .example)) == nil,
                  "Canvas append must match the current page")
        let escaped = try LiveCanvas.parse(input.replacingOccurrences(of: "Green tree", with: "<tree> & leaves"))
        try check(escaped.svg(strokes: []).contains("&lt;tree&gt; &amp; leaves"), "Canvas SVG escaping")
        for (old, bad) in [("#3df", "url(bad)"), ("#3df", "#1234567"), ("0.2", "true"), ("0.2", "11"),
                           ("M1", "M101"), ("M1", "L1"), ("h3", "<script>"), ("h3", "h3e4"),
                           ("v2", "v2" + String(repeating: "h0", count: 260)), ("true", "1")] {
            let unsafe = detail.replacingOccurrences(of: old, with: bad)
            try check((try? LiveCanvas.parse(unsafe)) == nil, "Canvas accepted invalid \(old)")
        }
        print("PASS Canvas tree, SVG export, companion round trip, layers and invalid input")
    }

    private static func check(_ condition: Bool, _ label: String) throws {
        if !condition { throw Failure(label) }
    }

    private static func memory() throws {
        let boundary = String(repeating: "é", count: 80)
        try check(LiveMemory.valid(boundary) && !LiveMemory.valid(boundary + "x"), "Location UTF-8 limit")
        for invalid in ["", " ", " padded", "trailing ", "line\nbreak", "a\tb", "SK-fixture", "sk_test_example", "Bearer example"] {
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
        for index in 0..<(LiveMemory.capacity + 2) { notes.add("Reports folder " + String(index)) }
        try check(notes.notes.count == LiveMemory.capacity && notes.notes.last == "Reports folder 2", "Approved note cap")
        try check(notes.lookup("where is my").isEmpty, "Unrelated lookup")
        notes.add("Annual reports in Numbers")
        let first = notes.lookup("Where are my annual reports?")
        let second = notes.lookup("reports")
        try check(first == ["Annual reports in Numbers", "Reports folder " + String(LiveMemory.capacity + 1)], "Rank and two-note cap")
        try check(second.count == 2 && Set(first + second).count == 4, "No repeated notes")
        try check(notes.lookup("reports").isEmpty, "Four-note session cap")
        var next = LiveMemory(notes.notes)
        try check(next.lookup("reports") == first, "A new session gets a new budget")

        let recent = ["Sketch the design review.", "Check the calendar."]
        var recall = LiveMemory(["Project notes in Pages"])
        try check(recall.lookup("design", recent: recent) == [recent[0]], "Relevant excerpt")
        try check(recall.lookup("resume", recent: recent) == [recent[1]], "Resume without duplicates")
        try check(recall.notes.count == 1, "Excerpts must not become confirmed preferences")
        var habits = LiveMemory(["Drafts in Pages", "Weekly résumé drafts in Notes", "I prefer short emails"])
        try check(habits.contains("DRAFTS  in pages"), "Duplicate recognition")
        try check(habits.lookup("résumé weekly drafts") == ["Weekly résumé drafts in Notes", "Drafts in Pages"], "Workflow ranking")
        habits.add("DRAFTS  in Pages")
        try check(habits.notes.count == 3 && habits.lookup("Pages drafts").isEmpty, "Duplicate cannot bypass retrieval budget")
        try check(habits.lookup("emails") == ["I prefer short emails"], "Preference retrieval")
        var reloaded = LiveMemory(habits.notes)
        try check(reloaded.lookup("resume") == ["Weekly résumé drafts in Notes"], "Repeated call and accent-insensitive lookup")
        reloaded.remove("I prefer short emails")
        try check(reloaded.lookup("emails").isEmpty, "Deleted fact returned")
    }

    private static func configuration() throws {
        let paired = LiveProtocol(desktop: true, memory: true, phoneMemory: true, recall: true)
        let offer = String(describing: paired.phoneOffer())
        try check(offer.contains("find_memory") && offer.contains("remember_memory") &&
                  offer.contains("free_space") && !offer.contains("run_shortcut") &&
                  !offer.contains("find_files"), "Phone tool scope and opt-in memory")
        let safe: [JSON] = [["type":"scroll", "keys":[String]()], ["type":"move", "keys":[String]()]]
        try check(!LiveBehavior().permitsNavigation(safe), "Routine mode must be opt-in")
        let routine = LiveBehavior(approvals: .routine)
        try check(routine.permitsNavigation(safe) && !routine.permitsNavigation([]) &&
                  !routine.permitsNavigation(safe + [["type":"click", "keys":[String]()]]) &&
                  !routine.permitsNavigation([["type":"scroll", "keys":["CTRL"]]]), "Unreviewed action boundary")
        let origin = URL(string: "https://example.com/start")
        let guide = URL(string: "https://example.com/docs/getting-started")
        try check(LiveDesktop.isReadingLink("getting started", from: origin, to: guide),
                  "Ordinary same-site reading link")
        for label in ["", "delete", "confirm purchase", "send email", "reset password", "approve transfer"] {
            try check(!LiveDesktop.isReadingLink(label, from: origin, to: guide), "Sensitive link title")
        }
        for url in ["https://other.example.com/docs", "http://example.com/docs",
                    "https://user@example.com/docs", "https://example.com/docs/confirm",
                    "https://example.com/docs/guide?token=abc", "https://example.com/docs/%64elete",
                    "https://example.com/checkout", "https://example.com/docs/installer.dmg",
                    "https://example.com/docs#click", "javascript:void(0)"] {
            try check(!LiveDesktop.isReadingLink("docs", from: origin, to: URL(string: url)), "Unverified destination")
        }
        try check(LiveBehavior.bounded(String(repeating:"🐬", count:500)).utf8.count == 1200, "Preferences size")
        for level in LiveBehavior.Eagerness.allCases {
            let config = LiveProtocol(desktop: true, memory: false, behavior: LiveBehavior(eagerness: level))
            guard let session = config.start()["session"] as? JSON,
                  session["speech_eagerness"] as? String == level.rawValue,
                  (session["instructions"] as? String)?.contains("Interruption policy") == true
            else { throw Failure("Interruption settings") }
        }
        for speed in LiveBehavior.Speed.allCases {
            let prefs = LiveBehavior(speed: speed, approvals: .routine, instructions: "private example")
            let wire = LiveProtocol(desktop:true, memory:false, behavior:prefs)
            for phone in [false, true] {
                guard let session = wire.start(fromPhone: phone)["session"] as? JSON,
                      let voice = session["instructions"] as? String,
                      let delegation = session["delegation"] as? JSON,
                      let backend = delegation["responses"] as? JSON,
                      let prompt = backend["instructions"] as? String else { throw Failure("Preferences") }
                try check(prompt.contains("folder names") && prompt.contains("Cmd+Shift+O") &&
                          prompt.contains("Spotlight") && prompt.contains("Cmd+Tab"), "Missing navigation strategy")
                try check(voice.contains("delegate the whole goal") && prompt.contains("continue until verified")
                          && prompt.contains("open_browser FIRST"), "Missing goal or browser routing")
                try check(voice.contains("private handoff") == !phone &&
                          prompt.contains("private handoff") == !phone, "Private access scope")
                try check(voice.contains("private example") == !phone && prompt.contains("private example") == !phone,
                          "Private preferences in phone request")
                try check((backend["reasoning"] as? JSON)?["effort"] as? String == speed.effort, "Model effort")
            }
        }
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
                var expected = ["open_browser", "update_canvas", "set_canvas_visibility", "style_transcript", "capture_call_controls"]
                if memory { expected += ["find_memory", "remember_memory"] }
                let phone = wire.start(fromPhone: true)
                let phoneData = try JSONSerialization.data(withJSONObject: phone)
                let payload = String(decoding: phoneData, as: UTF8.self)
                try check(!payload.contains("find_memory") && !payload.contains("remember_memory"), "Phone exposed Mac memory")
                if desktop { expected += ["mac_desktop", "mac_direct", "write_text", "open_app", "annotate_screen"] }
                let names = tools.compactMap { $0["name"] as? String }
                try check(names.sorted() == expected.sorted(), "Tool opt-in")
                try check(backend["parallel_tool_calls"] as? Bool == false, "Parallel tools enabled")
                for tool in tools {
                    guard tool["type"] as? String == "function",
                          let schema = tool["parameters"] as? JSON,
                          schema["additionalProperties"] as? Bool == false,
                          tool["strict"] as? Bool == true else { throw Failure("Loose function schema") }
                    if tool["name"] as? String == "mac_desktop" {
                        let required = schema["required"] as? [String]
                        try check(required?.sorted() == ["actions", "frame_id"], "Desktop frame and actions required")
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

    private static func desktop(_ id: String, frame: Int = 0,
                                actions: String = #"[{"type":"screenshot"}]"#) -> JSON {
        ["type": "function_call", "name": "mac_desktop", "call_id": id, "status": "completed",
         "arguments": #"{"frame_id":\#(frame),"actions":\#(actions)}"#]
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
        var launch = LiveProtocol(desktop: true, memory: false)
        var app: JSON = ["type": "function_call", "name": "open_app", "call_id": "launch",
                         "arguments": #"{"app":"Calendar"}"#]
        guard case .openApp("launch", let target)? = try launch.call(envelope(app)), target.rawValue == "Calendar"
        else { throw Failure("App launch") }
        try reject(app, desktop:false)
        for name in ["System Settings", "Mac settings", "My Browser Beta", "Blender", "Adobe Photoshop 2026"] {
            var request = app
            request["call_id"] = name
            request["arguments"] = #"{"app":"\#(name)"}"#
            guard case .openApp? = try launch.call(envelope(request)) else { throw Failure("App name routing") }
        }
        var unknown = app
        unknown["call_id"] = "missing"
        unknown["name"] = "unknown_tool"
        do { _ = try launch.call(envelope(unknown)); throw Failure("Unexpected tool accepted") }
        catch LiveProtocol.Failure.invalid { try check(launch.rejectedFunctionID == "missing", "Rejected ID missing") }
        guard try launch.call(envelope(unknown)) == nil, launch.rejectedFunctionID == nil else { throw Failure("Replayed error") }
        guard case .desktop? = try launch.call(envelope(desktop("after-error"))) else { throw Failure("Recovery failed") }
        for args in [#"{"app":"Terminal"}"#, #"{"app":"../Notes"}"#, #"{"app":"Finder","url":"file:///"}"#] {
            app["arguments"] = args
            try reject(app)
        }
        var wire = LiveProtocol(desktop: true, memory: true)
        let edit: JSON = ["type": "function_call", "name": "write_text", "call_id": "doc",
                          "arguments": #"{"text":"Hello 🌊\nCafé"}"#]
        guard case .write("doc", "Hello 🌊\nCafé")? = try wire.call(envelope(edit)),
              case nil = try wire.call(envelope(edit)) else { throw Failure("Document editing") }
        try reject(edit, desktop: false)
        try reject(edit.merging(["arguments": #"{"text":"OK","send":true}"#]) { _, new in new })
        let mark: JSON = ["type": "function_call", "name": "annotate_screen", "call_id": "fish",
                          "arguments": #"{"frame_id":1,"marks":[{"kind":"ring","points":[{"x":5,"y":18},{"x":72,"y":46}],"label":"Fish"}]}"#]
        guard case .annotate("fish", let ring)? = try wire.call(envelope(mark)), ring.frameID == 1,
              case nil = try wire.call(envelope(mark)) else { throw Failure("Screen marks") }
        try reject(mark, desktop: false)
        let style: JSON = ["type":"function_call", "name":"style_transcript", "call_id":"caption",
                           "arguments":#"{"x":0,"y":100,"size":30,"text":"red","background":"yellow"}"#]
        let capture: JSON = ["type":"function_call", "name":"capture_call_controls", "call_id":"capture", "arguments":"{}"]
        guard case .captureControls("capture")? = try wire.call(envelope(capture)),
              case nil = try wire.call(envelope(capture)) else { throw Failure("Call control capture") }
        try reject(capture.merging(["arguments": #"{"full_screen":true}"#]) { _, new in new })
        var appearance = CaptionStyle()
        try check(appearance.automatic, "Automatic caption placement")
        guard case .captions(_, let change)? = try wire.call(envelope(style)) else { throw Failure("Caption style") }
        appearance.apply(change)
        try check(!appearance.automatic && appearance.x == 0 && appearance.y == 100 && appearance.size == 30 &&
                  appearance.ink?.svg == "#FF0000" && appearance.background?.svg == "#FFFF00", "Caption update")
        appearance.apply(CaptionStyle.Change(["x":50,"y":0,"size":0,"text":"default","background":"default"])!)
        try check(appearance.automatic, "Caption reset")
        for value: Any in [true, 3.5, 65, 1, -2] {
            try check(CaptionStyle.Change(["x":0,"y":0,"size":value,"text":"","background":""]) == nil, "Invalid size")
        }
        let shot = desktop("shot")
        let click = #"[{"type":"click","button":"left","x":14,"y":28}]"#
        let wait = #"[{"type":"wait"}]"#
        let context = #"[{"type":"click","button":"right","x":50,"y":100,"keys":[]}]"#
        let shortcut = #"[{"type":"keypress","keys":["command","k"]}]"#
        var navigation = LiveProtocol(desktop: true, memory: false)
        let arrows = #"[{"type":"keypress","keys":["up"]},{"type":"keypress","keys":["right arrow"]},{"type":"keypress","keys":["←"]}]"#
        try reject(desktop("without-grant", actions: arrows))
        var local = LiveProtocol(desktop: true, memory: false, behavior: LiveBehavior(approvals: .handsFree))
        guard case .desktop("ordered", 0, let moves)? = try local.call(envelope(desktop("ordered", actions: arrows))),
              moves.count == 3, moves.allSatisfy(LiveDesktop.plainArrow),
              case nil = try local.call(envelope(desktop("ordered", actions: arrows)))
        else { throw Failure("Hands-free arrow sequence") }
        for (index, action) in [
            #"[{"type":"next_tab"}]"#, #"[{"type":"previous_tab"}]"#,
            #"[{"type":"keypress","keys":["Command-Option-Down"]}]"#,
            #"[{"type":"keypress","keys":["⌥⌘↑"]}]"#
        ].enumerated() {
            guard case .desktop(_, 0, _)? = try local.call(envelope(desktop("tab-" + String(index), actions: action)))
            else { throw Failure("Hands-free browser tabs") }
        }
        for (index, action) in [shortcut, click,
            #"[{"type":"keypress","keys":["cmd","opt","q"]}]"#,
            #"[{"type":"next_tab"},{"type":"keypress","keys":["down"]}]"#,
            #"[{"type":"keypress","keys":["up","down"]}]"#,
            #"[{"type":"keypress","keys":["enter"]}]"#,
            #"[{"type":"keypress","keys":["down"]},{"type":"keypress","keys":["cmd","up"]}]"#].enumerated() {
            do {
                _ = try local.call(envelope(desktop("invalid-keys-" + String(index), actions: action)))
                throw Failure("Unsafe direct keyboard input")
            } catch LiveProtocol.Failure.invalid {}
        }
        let menu = desktop("context", frame: 2, actions: context)
        guard case .desktop("context", 2, let right)? = try navigation.call(envelope(menu)),
              right.first?["button"] as? String == "right", case nil = try navigation.call(envelope(menu)),
              case .desktop("keys", 3, let keyboard)? = try navigation.call(
                envelope(desktop("keys", frame: 3, actions: shortcut))),
              keyboard.first?["keys"] as? [String] == ["command","k"]
        else { throw Failure("Right-click or shortcut delivery") }
        guard case nil = try wire.call(envelope(shot, type: "response.output_item.added")),
              case .desktop("shot", 0, let actions)? = try wire.call(envelope(shot)),
              actions.count == 1, actions.first?["type"] as? String == "screenshot",
              case nil = try wire.call(envelope(shot, delegation: "other")),
              case .desktop("click", 7, let inputs)? = try wire.call(envelope(desktop("click", frame: 7, actions: click))),
              inputs.first?["type"] as? String == "click",
              case .desktop("wait", 0, _)? = try wire.call(envelope(desktop("wait", actions: wait))),
              case .find("lookup", "reports")? = try wire.call(envelope(location("lookup", "find_memory"))),
              case .remember("store", "reports")? = try wire.call(envelope(location("store", "remember_memory"))),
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
        let hide: JSON = ["type": "function_call", "name": "set_canvas_visibility", "call_id": "hide",
                          "arguments": #"{"visible":false}"#]
        guard case .canvasVisibility("hide", false)? = try voice.call(envelope(hide)) else { throw Failure("Hide Canvas") }
        try reject(hide.merging(["arguments": #"{"visible":1}"#]) { _, new in new })
        try reject(page)
        try reject(open.merging(["arguments": #"{"url":"file:///bad"}"#]) { _, new in new })
        try reject(shot, delegation: "")
        try reject(shot, desktop: false)
        try reject(location("x"), memory: false)
        try reject(location("x", "find_memory"), memory: false)
        try reject(location("x", "remember_memory"), memory: false)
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
        try reject(["type": "computer_call", "call_id": "legacy", "status": "completed",
                    "actions": [["type": "screenshot"]]])
        try reject(desktop("empty", actions: "[]"))
        let batch = Array(repeating: #"{"type":"click","x":1,"y":1,"button":"left"}"#, count: 9)
        try reject(desktop("oversize", frame: 1, actions: "[" + batch.joined(separator: ",") + "]"))
        try reject(desktop("unsupported", frame: 1, actions: #"[{"type":"execute"}]"#))
        try reject(desktop("no-frame", actions: click))
        try reject(desktop("negative-frame", frame: -1, actions: click))
        try reject(desktop("out-of-range", frame: LiveProtocol.maxFrameID + 1, actions: click))
        try reject(desktop("old-frame", frame: 1))
        try reject(desktop("mixed", actions: #"[{"type":"wait"},{"type":"screenshot"}]"#))
        for value in ["true", "1.5", "null", #""1""#] {
            var badFrame = shot
            badFrame["arguments"] = #"{"frame_id":\#(value),"actions":\#(click)}"#
            try reject(badFrame)
        }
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
            let limit = LiveProtocol.maxTaskCalls
            for index in 0..<(limit + 2) {
                let item = screen ? desktop(String(index)) : location(String(index))
                do {
                    if case nil = try wire.call(envelope(item)) { throw Failure("Ignored valid call") }
                    try check(index < limit, "Task budget exceeded")
                } catch LiveProtocol.Failure.taskLimit(let id, let first) {
                    try check(index >= limit && id == String(index) && first == (index == limit), "Task limit timing")
                    guard case nil = try wire.call(envelope(item)) else { throw Failure("Replayed blocked action") }
                }
            }
            let next = screen ? desktop("next", frame: 48, actions: #"[{"type":"click","x":1,"y":1,"button":"left","keys":[]}]"#) : location("next")
            guard let _ = try wire.call(envelope(next, delegation: "new-task")),
                  case nil = try wire.call(envelope(next, delegation: "replay")) else { throw Failure("New task or replay") }
            if screen {
                let note = try LiveAnnotation.parse(#"{"frame_id":48,"marks":[]}"#)
                try check(note.frameID == 48, "Annotation frame after twelve desktop calls")
            }
        }
    }

    private static func results() throws {
        let bytes = Data([0xff, 0xd8, 0xff, 0xd9])
        let image = LiveProtocol.result("visual", jpeg: bytes, frameID: 1, width: 640, height: 400, applied: false)
        let note = "Reports → \"Recents\""
        let function = try LiveProtocol.result("lookup", fields: ["locations": [note]])
        guard JSONSerialization.isValidJSONObject(image), JSONSerialization.isValidJSONObject(function),
              image["type"] as? String == "response.item.create",
              function["type"] as? String == "response.item.create",
              let imageID = image["event_id"] as? String, let functionID = function["event_id"] as? String,
              imageID != functionID,
              let visual = image["item"] as? JSON, visual["call_id"] as? String == "visual",
              visual["type"] as? String == "function_call_output",
              let parts = visual["output"] as? [JSON], parts.count == 2,
              parts[0]["type"] as? String == "input_text", let info = parts[0]["text"] as? String,
              info.contains("frame_id=1,"), info.contains("640x400"), info.contains("No input dispatched"),
              parts[1]["type"] as? String == "input_image", parts[1]["detail"] as? String == "original",
              parts[1]["image_url"] as? String == "data:image/jpeg;base64," + bytes.base64EncodedString(),
              let lookup = function["item"] as? JSON, lookup["call_id"] as? String == "lookup",
              lookup["type"] as? String == "function_call_output",
              let output = lookup["output"] as? String,
              let fields = try JSONSerialization.jsonObject(with: Data(output.utf8)) as? JSON,
              fields["locations"] as? [String] == [note] else { throw Failure("Result serialization") }
        let resumed = LiveProtocol.result("paused", jpeg: bytes, frameID: 3, width: 640, height: 400,
                                          applied: false, takeover: true)
        guard let handoff = resumed["item"] as? JSON, let fresh = handoff["output"] as? [JSON],
              let message = fresh.first?["text"] as? String, message.contains("Manual takeover"),
              message.contains("frame_id=3,"), !message.contains("No input dispatched")
        else { throw Failure("A takeover can interrupt a partially applied batch") }
        let next = LiveProtocol.result("click", jpeg: bytes, frameID: 2, width: 640, height: 400, applied: true)
        guard let item = next["item"] as? JSON, item["call_id"] as? String == "click",
              item["type"] as? String == "function_call_output",
              let content = item["output"] as? [JSON], content.count == 2,
              let state = content[0]["text"] as? String, state.contains("frame_id=2,"),
              state.contains("Input dispatched"), content[1]["type"] as? String == "input_image"
        else { throw Failure("Subsequent desktop frame") }
    }
}
