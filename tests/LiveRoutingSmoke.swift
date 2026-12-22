import AppKit

// Exercise the real tool schema, parser and destination resolver. The process
// has no LiveSession or launcher, and never opens a URL or loads bundle code.
@main @MainActor
struct LiveRoutingSmoke {
    typealias JSON = LiveProtocol.JSON

    private static func request(_ name: String, _ arguments: JSON, id: String) throws -> JSON {
        let bytes = try JSONSerialization.data(withJSONObject: arguments)
        let item: JSON = ["type": "function_call", "name": name, "status": "completed",
                          "call_id": id, "arguments": String(decoding: bytes, as: UTF8.self)]
        let event: JSON = ["type": "response.output_item.done", "item": item]
        return ["type": "response.event", "delegation_id": "offline", "event": event]
    }

    // Exercise the serialized session, including phone overrides and scope.
    private static func checkInstructions() {
        for approval in LiveBehavior.Approvals.allCases {
            for screen in [false, true] {
                for phone in [false, true] {
                    let local = LiveBehavior(approvals: approval)
                    let behavior = phone ? local.forPhone(handsFree: approval == .handsFree) : local
                    let wire = LiveProtocol(desktop: screen, memory: true, browsing: !phone, behavior: behavior)
                    let session = wire.start(fromPhone: phone)["session"] as! JSON
                    let voice = session["instructions"] as! String
                    let backend = (session["delegation"] as! JSON)["responses"] as! JSON
                    let policy = backend["instructions"] as! String
                    let tools = Set((backend["tools"] as! [JSON]).map { $0["name"] as! String })
                    // Default instructions only. Custom text has its own limit.
                    precondition(voice.utf8.count <= 2100 && policy.utf8.count <= 4000)
                    precondition(voice.contains("Stay silent") && voice.contains("halt silently"))
                    precondition(voice.contains("Never ask for a second confirmation"))
                    precondition(voice.contains("active app’s active tab") == screen)
                    precondition(policy.contains("active app’s active tab") == screen)
                    precondition(policy.contains("verified result") && policy.contains("Never bypass review"))
                    for prompt in [voice, policy] {
                        precondition(prompt.contains("required app or method") && prompt.contains("Never claim payment"))
                    }
                    for tool in ["open_browser", "update_canvas", "mac_desktop", "write_text", "open_app",
                                 "browse_workspace", "annotate_screen", "find_memory", "remember_memory"] {
                        precondition(policy.contains(tool) == tools.contains(tool), tool)
                    }
                    precondition(policy.contains("Never type moves as text") == screen)
                    precondition(voice.contains("direction-only moves locally") == (screen && approval == .handsFree))
                    let direct = screen && (approval == .handsFree || (!phone && approval == .guided))
                    precondition(policy.contains("frame_id 0") == direct)
                    precondition(voice.contains("Approvals appear on their phone") == (screen && phone && approval != .handsFree))
                }
            }
        }
        print("PASS 16 instruction and tool combinations across Mac and paired phone")
    }

    private static func checkModels() {
        checkInstructions()
        let suite = "dev.scubadive.models." + UUID().uuidString
        let defaults = UserDefaults(suiteName: suite)!
        defer { defaults.removePersistentDomain(forName: suite) }
        precondition(LiveBehavior.local(defaults).backend == .luna)
        precondition(LiveBehavior.local(defaults).eagerness == .high)
        defaults.set("medium", forKey: LiveBehavior.eagernessKey)
        defaults.set("other-model", forKey: LiveBehavior.backendKey)
        precondition(LiveBehavior.local(defaults).backend == .luna)
        defaults.set("private preference", forKey: LiveBehavior.instructionsKey)
        defaults.set("handsFreeLocal", forKey: LiveBehavior.Approvals.key)
        defaults.set(true, forKey: LiveBehavior.decisionsKey)
        for id in ["gpt-6-luna", "gpt-6.2-sol", "gpt-6.3-astra"] {
            defaults.set(id, forKey: LiveBehavior.backendKey)
            for speed in LiveBehavior.Speed.allCases {
                defaults.set(speed.rawValue, forKey: LiveBehavior.speedKey)
                let prefs = LiveBehavior.local(defaults)
                precondition(prefs.backend.rawValue == id && prefs.modelDiagnostic.contains(id))
                precondition(prefs.phoneBehavior.approvals == .review)
                let phone = LiveProtocol.phoneConfiguration(behavior: prefs)!
                let optedIn = prefs.forPhone(handsFree: true)
                precondition(optedIn.approvals == .handsFree && optedIn.phoneHandsFree)
                precondition(optedIn.instructions.isEmpty && !optedIn.quickDecisions)
                let automatic = LiveProtocol.phoneConfiguration(behavior: optedIn)!
                precondition(String(describing: automatic).contains("Hands-free dispatches input"))
                precondition(!String(describing: automatic).contains("Approvals appear on their phone"))
                for config in [phone, automatic, LiveProtocol(desktop: true, memory: false, behavior: prefs).start()["session"] as! JSON] {
                    let voice = config["instructions"] as! String
                    let backend = (config["delegation"] as! JSON)["responses"] as! JSON
                    let policy = backend["instructions"] as! String
                    precondition(voice.contains("delegate the full restart") && voice.contains("carry a clear yes"))
                    precondition(policy.contains("confirm the restart once") && !policy.contains("Never confirm a reset"))
                    precondition(policy.contains("play or move alone never authorizes a restart"))
                    precondition(policy.contains("Stop on denial or expiry") == !policy.contains("Hands-free dispatches input"))
                }
                let video = LiveProtocol(desktop: true, memory: true, behavior: prefs)
                let audio = LiveProtocol(desktop: false, memory: false, behavior: prefs)
                for session in [phone, video.start()["session"] as! JSON, audio.start()["session"] as! JSON] {
                    let backend = (session["delegation"] as! JSON)["responses"] as! JSON
                    let voice = session["instructions"] as! String
                    precondition(session["model"] as? String == "gpt-live-1.2")
                    precondition(backend["model"] as? String == id)
                    precondition((backend["reasoning"] as? JSON)?["effort"] as? String == speed.effort)
                    precondition(session["speech_eagerness"] as? String == "medium")
                    precondition((backend["service_tier"] as? String) == (speed == .priority ? "priority" : nil))
                    precondition(speed.isFast == (speed.effort == "low"))
                    precondition(backend["parallel_tool_calls"] as? Bool == false)
                    precondition(voice.contains("Backchannel policy:") && voice.contains("Interruption policy:"))
                    precondition(voice.contains("Delegation policy:") && voice.contains("Keep listening"))
                    precondition(JSONSerialization.isValidJSONObject(session))
                }
                precondition(phone["triggers"] == nil && !String(describing: phone).contains("private preference"))
                defaults.set("changed", forKey: LiveBehavior.backendKey)
                precondition(String(describing: video.start()).contains(id))
                defaults.set(id, forKey: LiveBehavior.backendKey)
            }
        }
        print("PASS 3 backend models × 4 speeds × Mac screen, voice and paired phone")
    }

    private static func checkApprovals() throws {
        let suite = "dev.scubadive.tests." + UUID().uuidString
        let defaults = UserDefaults(suiteName: suite)!
        defer { defaults.removePersistentDomain(forName: suite) }
        precondition(LiveBehavior.local(defaults).approvals == .review)
        defaults.set(true, forKey: "live.routineActions")
        precondition(LiveBehavior.local(defaults).approvals == .routine)
        defaults.set("handsFree", forKey: LiveBehavior.Approvals.key)
        precondition(LiveBehavior.local(defaults).approvals == .guided)
        for mode in LiveBehavior.Approvals.allCases {
            defaults.set(mode.rawValue, forKey: LiveBehavior.Approvals.key)
            let prefs = LiveBehavior.local(defaults)
            precondition(prefs.approvals == mode)
            var wire = LiveProtocol(desktop: true, memory: false, behavior: prefs)
            for kind in ["move", "click"] {
                let action: JSON = ["type": kind, "x": 40, "y": 50, "keys": [String]()]
                let input: JSON = ["frame_id": 1, "actions": [action]]
                guard case .desktop(_, 1, let actions)? = try wire.call(request("mac_desktop", input, id: kind))
                else { fatalError("Missing desktop request") }
                precondition(prefs.permitsNavigation(actions) == (mode != .review && kind == "move"))
            }
            for desktop in [false, true] {
                for eligible in [false, true] {
                    precondition(!mode.permits(eligible, fromPhone: true, desktop: desktop))
                    precondition(mode.permits(eligible, fromPhone: true, desktop: desktop, phoneHandsFree: true)
                        == (mode == .handsFree && desktop))
                    let expected = eligible ? mode != .review : desktop && mode == .handsFree
                    precondition(mode.permits(eligible, fromPhone: false, desktop: desktop) == expected)
                }
            }
            let prompt = String(describing: wire.start())
            precondition(prompt.contains("Hands-free dispatches input") == (mode == .handsFree))
            precondition(!String(describing: wire.start(fromPhone: true)).contains("Hands-free dispatches input"))
        }
        defaults.set(true, forKey: LiveBehavior.decisionsKey)
        for mode in LiveBehavior.Approvals.allCases {
            defaults.set(mode.rawValue, forKey: LiveBehavior.Approvals.key)
            let prefs = LiveBehavior.local(defaults)
            for screen in [false,true] {
                let wire = LiveProtocol(desktop:screen,memory:false,behavior:prefs)
                let config = wire.start()["session"] as! JSON
                let enabled = mode == .handsFree && screen
                precondition((config["triggers"] != nil) == enabled)
                precondition((wire.start(fromPhone:true)["session"] as! JSON)["triggers"] == nil)
                precondition((config["delegation"] as? JSON)?["type"] as? String == "responses")
                if enabled {
                    let trigger = (config["triggers"] as! [JSON])[0]
                    precondition(trigger["event_type"] as? String == "session.input_transcript.delta")
                    precondition(trigger["type"] as? String == "decisions")
                }
            }
        }
        defaults.set("unknown", forKey: LiveBehavior.Approvals.key)
        precondition(LiveBehavior.local(defaults).approvals == .review)
        for canvas in [LiveCanvas.example, LiveCanvas.diagramExample] {
            let bytes = try JSONSerialization.data(withJSONObject: canvas.phoneDocument)
            let decoded = try LiveCanvas.parse(String(decoding: bytes, as: UTF8.self))
            precondition(decoded == canvas)
        }
    }

    private static func checkVideoProgress() throws {
        var wire = LiveProtocol(desktop: true, memory: false, behavior: .init(approvals: .handsFree), streamInputs: true)
        func step(_ id: String, _ action: JSON, task: String = "d4") throws -> LiveProtocol.Call? {
            var event = try request("mac_desktop", ["frame_id":0, "actions":[action]], id:id)
            event["delegation_id"] = task
            return try wire.call(event)
        }
        let refresh: JSON = ["type":"refresh_view"]
        guard case .desktop? = try step("view", refresh), try step("view", refresh) == nil else {
            fatalError("Refresh or deduplication failed")
        }
        for index in 2...17 {
            let id = String(index)
            do {
                _ = try step(id, ["type":"wait"])
                fatalError("Unbounded video polling")
            } catch LiveProtocol.Failure.repeatedView(let callID, let first) {
                precondition(id == callID && first == (index == 2))
            }
        }
        guard case .desktop? = try step("other", refresh, task:"independent"),
              case .desktop? = try step("move", ["type":"drag", "keys":[String](), "path":[["x":450,"y":700],["x":450,"y":500]]]),
              case .desktop? = try step("after", refresh) else { fatalError("A real action must reset the guard") }
        let site: JSON = ["type":"open_site", "host":"chess.com"]
        guard case .desktop? = try step("new", site),
              LiveBrowser.requestedSite("That worked. Can you open in a new tab chess.com")?.absoluteString == "https://chess.com/",
              LiveBrowser.requestedSite("Open example.org in a new tab.")?.host == "example.org"
        else { fatalError("Missing new tab route") }
        for host in ["localhost", "127.0.0.1", "demo.local", "example.org/path", "other@example.org",
                     "example.org:443", "https://example.org", "example.org?x", "example.org#fragment"] {
            precondition(LiveBrowser.siteURL(host) == nil)
        }
        for phrase in ["Don't open chess.com in a new tab", "I said open chess.com in a new tab",
                       "Open in a new tab chess.com and buy", "Open chess.com/settings in a new tab"] {
            precondition(LiveBrowser.requestedSite(phrase) == nil)
        }
        print("PASS 17-refresh replay, independent goals, action recovery and new tab scope")
    }

    static func main() throws {
        try checkVideoProgress()
        checkModels()
        var wire = LiveProtocol(desktop: true, memory: false)
        guard let session = wire.start()["session"] as? JSON,
              let delegation = session["delegation"] as? JSON,
              let backend = delegation["responses"] as? JSON,
              let tools = backend["tools"] as? [JSON],
              let launch = tools.first(where: { $0["name"] as? String == "open_app" }),
              let parameters = launch["parameters"] as? JSON,
              let properties = parameters["properties"] as? JSON,
              let field = properties["app"] as? JSON,
              field["type"] as? String == "string", field["enum"] == nil,
              parameters["required"] as? [String] == ["app"],
              parameters["additionalProperties"] as? Bool == false
        else { fatalError("Expected one app name, with no path or arguments") }

        let names = ["Calendar", "Calculator", "Notes", "Reminders", "TextEdit", "Maps",
                     "Finder", "Preview", "Clock", "System Settings"]
        for name in names {
            let event = try request("open_app", ["app": name], id: name)
            guard case .openApp(let id, let app)? = try wire.call(event),
                  id == name, app.rawValue == name,
                  let url = LiveApp.destination(app), url == app.url, url.isFileURL,
                  let bundle = Bundle(url: url), bundle.bundleIdentifier?.hasPrefix("com.apple.") == true,
                  let executable = bundle.executableURL, FileManager.default.isExecutableFile(atPath: executable.path)
            else { fatalError("Unavailable or invalid built-in app route for \(name)") }
        }
        for name in ["Settings.app", "System Preferences", "Mac settings", "macOS settings", "settings"] {
            let event = try request("open_app", ["app": name], id: name)
            guard case .openApp(_, let settings)? = try wire.call(event),
                  settings.rawValue == "System Settings", let resolved = settings.url,
                  resolved.lastPathComponent == "System Settings.app"
            else { fatalError("Settings alias not recognized") }
        }
        for name in ["Terminal", "terminal.app", "Ｔｅｒｍｉｎａｌ", "Notes --help", "Safari -private",
                     "../Mail", "file:///Applications/X.app", "https://example.invalid", "App; quit",
                     "App\\Name", "App\nName", ""] {
            precondition(!LiveApp.validName(name) && LiveApp.installed(name) == nil, "Unsafe app name")
        }
        let music = try request("open_app", ["app": "Music"], id: "installed")
        guard case .openApp("installed", let requested)? = try wire.call(music),
              let destination = requested.url,
              Bundle(url: destination)?.bundleIdentifier?.lowercased() == "com.apple.music",
              LiveApp.installed("music.app") == destination,
              let missing = LiveApp(rawValue: "Scubadive Missing Fixture " + UUID().uuidString),
              LiveApp.destination(missing) == nil
        else { fatalError("Installed app lookup must use a complete, unambiguous name") }
        let browser = try request("open_browser", [:], id: "browser")
        guard case .openBrowser("browser")? = try wire.call(browser),
              let registered = NSWorkspace.shared.urlForApplication(toOpen: URL(string: "https://example.invalid/")!),
              let resolved = LiveApp.destination(nil), resolved.isFileURL,
              resolved.standardizedFileURL == registered.standardizedFileURL
        else { fatalError("Default HTTPS application unavailable or routed incorrectly") }

        for name in ["Browser", "Web Browser", "my browser", "default browser", "My   Default Web Browser"] {
            guard case .openBrowser? = try wire.call(request("open_app", ["app": name], id: name))
            else { fatalError("Generic browser requests must bypass installed app search") }
        }
        let named = try request("open_app", ["app": "Dia"], id: "named")
        guard case .openApp(_, let explicit)? = try wire.call(named), explicit.rawValue == "Dia"
        else { fatalError("Preserve explicitly named browsers") }
        precondition(LiveApp.isPasswords(URL(fileURLWithPath: "/System/Applications/Passwords.app")))
        precondition(!LiveApp.isPasswords(resolved))
        try checkApprovals()
        try LiveDesktop.selfTest()
        print("PASS \(names.count) system apps, default browser, approval policy and synthetic desktop events")
    }
}
