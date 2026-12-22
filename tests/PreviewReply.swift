
import SwiftUI

extension LiveSession {
    func checkPrewarming() {
        let session = LiveSession()
        let now = ContinuousClock.now
        precondition(session.canPrewarm(at: now))
        session.rejectInstantTicket(at: now)
        precondition(!session.canPrewarm(at: now.advanced(by: .seconds(299))))
        precondition(session.canPrewarm(at: now.advanced(by: .seconds(300))))
        print("PASS temporary Instant Connect cooldown after rejection")
    }

    // Exercise routing with the preview's in-memory History and no transport.
    func checkDelayedResponse() {
        let session = LiveSession()
        session.phase = .talking
        session.textMode = false
        session.allowDesktop = true
        session.wire = LiveProtocol(desktop: true, memory: false, behavior: .init(speed: .fast, approvals: .handsFree))
        func response(_ id: String, _ type: String, item: JSON? = nil) {
            var body: JSON = ["type": type]
            if let item { body["item"] = item }
            session.handle(["type":"response.event", "delegation_id":id, "event":body])
        }
        session.handle(["type":"session.input_transcript.delta", "delta":"Open my browser"])
        precondition(session.shortcutTask != nil)
        session.handle(["type":"session.input_transcript.delta", "delta":" history"])
        precondition(session.shortcutTask == nil)
        session.readMode = true
        func reply(_ text: String, phase: String = "final_answer") {
            response("send", "response.output_item.done", item: [
                "type": "message", "phase": phase, "content": [["text": text]]
            ])
        }
        func speech(_ text: String) {
            session.handle(["type": "session.output_transcript.delta", "delta": text])
        }
        session.handle(["type":"session.input_transcript.delta","delta":"Play e4","start_ms":1500])
        for fragment in ["Playing", " e", "4", "."] {
            speech(fragment)
            precondition(session.spoken.isEmpty)
        }
        session.handle(["type":"session.input_transcript.delta","delta":"Open Notes","start_ms":2100])
        speech("Got it, ")
        speech("working on that.")
        reply("Checking the chat.", phase: "commentary")
        reply("[done]")
        precondition(session.spoken.isEmpty)
        reply("Focus the intended chat.")
        speech("Please click the chat first.")
        precondition(session.spoken == "Focus the intended chat.")
        session.handle(["type":"session.input_transcript.delta","delta":"What is the status?","start_ms":3000])
        precondition(session.spoken == "Focus the intended chat.")
        speech("Build ")
        speech("passed.")
        precondition(session.spoken == "Build passed.")
        session.handle(["type":"session.input_transcript.delta","delta":"Was it paid?","start_ms":4000])
        reply("The payment was processed successfully.")
        precondition(session.spoken.contains("can’t verify"))
        let retained = session.spoken
        session.handle(["type":"session.input_transcript.delta", "delta":"Move it", "start_ms":5000])
        session.handle(["type":"session.delegation.created", "delegation":["id":"reposition"]])
        precondition(session.firstToolPending?.id == "reposition")
        response("reposition", "response.created")
        for fragment in ["Yes", ", moving", " that now."] {
            speech(fragment)
            precondition(session.spoken == retained)
        }
        response("reposition", "response.completed")
        speech("All sorted.")
        precondition(session.spoken == retained)
        session.handle(["type":"session.input_transcript.delta", "delta":"Which day?", "start_ms":7000])
        speech("Tuesday.")
        precondition(session.spoken == "Tuesday.")
        session.handle(["type":"session.input_transcript.delta", "delta":"Move it", "start_ms":9000])
        session.handle(["type":"session.delegation.created", "delegation":["id":"send"]])
        reply("Which window?")
        precondition(session.spoken == "Which window?")
        response("send", "response.completed")
        print("PASS silent delegated action, late narration, next answer and essential clarification")
        session.textMode = true
        session.spoken = ""
        reply("[done]")
        precondition(session.spoken.isEmpty)
        reply("Go")
        precondition(session.spoken == "Go")
        session.textMode = false
        print("PASS silent action completion, no duplicate read reply, questions and blockers")
        response("old", "response.created")
        precondition(session.working && session.status != "Working")
        let old = session.responseStart!.time
        session.expireResponse(started: old)
        precondition(session.canSubmitText && session.phase == .talking)
        response("fresh", "response.created")
        session.expireResponse(started: old)
        let late: JSON = ["type":"function_call", "name":"open_browser", "arguments":"{}", "call_id":"late"]
        response("old", "response.output_item.done", item:late)
        response("old", "response.completed")
        response("old", "response.failed")
        response("fresh", "response.output_item.done", item:late)
        precondition(session.command == nil && session.working && session.phase == .talking)
        response("fresh", "response.completed")
        precondition(session.canSubmitText && session.responseTimer == nil)
        response("interrupted", "response.created")
        response("interrupted", "response.cancelled")
        precondition(session.canSubmitText && session.phase == .talking)
        response("corrected", "response.created")
        response("interrupted", "response.failed")
        precondition(session.working && session.phase == .talking)
        response("corrected", "response.completed")
        let workspace = LiveWorkspace.shared
        let previous = workspace.canvas
        response("draw", "response.created")
        response("draw", "response.output_item.added",
                 item: ["type":"function_call","name":"update_canvas","id":"ink","call_id":"c"])
        func delta(_ id: String, _ text: String) {
            session.handle(["type":"response.event","delegation_id":"draw",
                "event":["type":"response.function_call_arguments.delta","item_id":id,"delta":text]])
        }
        let first = #"{"append":false,"title":"Preview","text":"","style":"numbered","items":[],"drawing":[{"kind":"line","color":"red","x":1,"y":1,"x2":2,"y2":2,"label":""}"#
        delta("wrong", first)
        precondition(!workspace.canvasVisible)
        delta("ink", String(first.dropLast()))
        precondition(!workspace.canvasVisible)
        delta("ink", "}")
        precondition(workspace.canvasVisible && workspace.canvas == previous)
        let panel = NSApp.windows.first { $0.isVisible && $0.contentView is NSHostingView<CanvasSketch> }!
        precondition(panel.ignoresMouseEvents && !panel.canBecomeKey && !panel.isOpaque &&
                     panel.frame == NSScreen.screens.first?.frame)
        delta("ink", #",{"kind":"line","color":"blue","x":2,"y":2,"x2":3,"y2":1,"label":""}"#)
        response("draw", "response.cancelled")
        precondition(!workspace.canvasVisible && workspace.canvas == previous)
        delta("ink", first)
        precondition(!workspace.canvasVisible)
        print("PASS partial drawing, transparent full-display geometry, click-through and cancellation")
        print("PASS cancelled shortcut, timeout recovery, stale tools and completion isolation")
    }

    // Drive the Mac side of the real phone review protocol without any
    // network, screen capture, or desktop event delivery.
    func checkPhoneClickReview() async throws {
        let session = LiveSession()
        let phone = PhoneLive(port: 0, readSavedKey: { fatalError("Unexpected key read") })
        defer { withExtendedLifetime(phone) {} }
        session.phase = .talking
        session.allowDesktop = true
        session.controllingPhone = phone
        session.wire = LiveProtocol(desktop: true, memory: false, behavior: LiveBehavior().forPhone(handsFree: false))
        let image = NSImage(size: NSSize(width: 200, height: 100), flipped: false) { rect in
            NSColor.white.setFill()
            rect.fill()
            return true
        }
        let preview = LiveDesktop.Preview(image: image, points: [CGPoint(x: 0.5, y: 0.5)],
                                          labels: "1. Left click", expires: .now.advanced(by: .seconds(20)))
        for allow in [true, false] {
            let pending = Task {
                try await session.allowRoutineOrReview(true, "Allow these Mac actions?", preview.labels,
                                                       button: "Allow once", preview: preview)
            }
            for _ in 0..<100 where session.review == nil { await Task.yield() }
            let response = await session.phoneRequest(["path": "/live/review"])
            guard let review = response["review"] as? JSON, let nonce = review["nonce"] as? String,
                  review["preview"] as? Bool == true else { fatalError("Missing phone click review") }
            let decision: JSON = ["path": "/live/decision", "nonce": nonce, "approved": allow]
            if allow {
                let premature = await session.phoneRequest(decision)
                precondition(premature["status"] as? Int == 403)
                let frame = await session.phoneRequest(["path": "/live/preview", "nonce": nonce])
                precondition(frame["jpeg"] as? String != nil)
            }
            let result = await session.phoneRequest(decision)
            let accepted = try await pending.value
            precondition(result["status"] as? Int == 204 && accepted == allow)
            let replay = await session.phoneRequest(decision)
            precondition(replay["status"] as? Int == 409)
        }
        session.arrowDelegation = "game"
        let stale = Task {
            await session.confirm("Press left?", "Arrow", button: "Allow once", preview: preview)
        }
        for _ in 0..<100 where session.review == nil { await Task.yield() }
        guard let old = session.review else { fatalError("Missing arrow review") }
        precondition(!LiveSession.changesTask("left then right"))
        precondition(!LiveSession.changesTask("after that open Calendar"))
        session.handle(["type":"session.input_transcript.delta", "delta":"So let's "])
        precondition(session.review != nil)
        session.handle(["type":"session.input_transcript.delta", "delta":"go to settings"])
        let allowed = await stale.value
        precondition(!allowed && session.review == nil && session.interruptedArrows.contains("game"))
        session.decide(old.id, allow:true)
        precondition(session.review == nil && session.phase == .talking)
        precondition(LiveHandoff.message(instruction:"", selection:"secret") == nil)
        precondition(LiveHandoff.message(instruction:"Hello", selection:"") == "Hello")
        precondition(LiveHandoff.message(instruction:"ask", selection:String(repeating:"a", count:2048)) == nil)
        print("PASS phone review, marked preview, decline, replay rejection, changed goal and handoff limits")
    }

    func previewHandoff(writing: Bool = true) {
        phase = .talking
        textMode = true
        compactHandoff = true
        self.writing = writing
    }

    func previewWork(_ value: Bool) { working = value }

    static func previewPhone(_ phone: PhoneLive) -> LiveSession {
        let session = LiveSession()
        session.phase = .talking
        session.status = "Listening"
        session.allowDesktop = true
        session.controllingPhone = phone
        session.since = .now.advanced(by: .seconds(-43))
        return session
    }

    func previewReply() {
        phase = .talking
        textMode = false
        readMode = true
        status = "Listening"
        spoken = "Wednesday has 8 meetings."
    }
}

extension LiveSession {
    func checkBringBack() {
        let workspace = LiveWorkspace.shared
        workspace.hide()
        workspace.endCall()
        // Start a new workspace without any panels to restore.
        taskScreen = .here
        moveTask()
        precondition(offscreen && canBringBack)
        bringTaskHere()
        precondition(taskScreen == .here && !needsDesktop && workspace.readerImage == nil)
        print("PASS workspace return and preview cleanup")
    }

    func previewOffer() {
        phase = .talking
        wire = LiveProtocol(desktop: true, memory: false, browsing: true, behavior: .init(approvals: .handsFree))
        working = true
        textMode = false
        spoken = ""
        taskScreen = .offer
    }

    func checkTaskScreen() async throws {
        let session = LiveSession()
        session.previewOffer()
        session.dismissOffer()
        precondition(session.taskScreen == .here)
        session.desktopCommand = true
        session.moveTask()
        precondition(!session.offscreen)
        session.desktopCommand = false
        session.moveTask()
        precondition(session.offscreen && !session.handsFree)
        let paused = await session.phoneRequest(["path":"/live/frame"])
        session.phoneDeadline?.cancel()
        precondition(paused["status"] as? Int == 204 && paused["jpeg"] == nil)
        session.handle(["type":"session.input_transcript.delta", "delta":"Open my browser"])
        precondition(session.shortcutTask == nil)
        let shortcut = LiveDirect(["action":"run_shortcut", "text":"Offline fixture", "folder":""])!
        let calls: [LiveProtocol.Call] = [.desktop("shot", 0, [["type":"screenshot"]]),
            .desktop("keys", 0, [["type":"keypress", "keys":["left"]]]), .write("edit", "never"),
            .openBrowser("launch"), .openApp("app", LiveApp(rawValue: "Notes")!), .direct("shortcut", shortcut)]
        for call in calls {
            precondition(call.needsMacScreen != nil)
            let result = try await session.process(call)
            let item = result["item"] as! JSON
            precondition((item["output"] as! String).contains("No Mac access"))
        }
        let doc = LiveCanvas(title: "Lisbon offsite", text: "Monday · Team planning", style: .checklist,
                             items: ["Confirm the meeting room", "Review the travel budget", "Draft the agenda"], drawing: [])
        _ = try await session.process(.canvas("note", doc))
        precondition(session.taskCanvas == doc && !LiveWorkspace.shared.canvasVisible)
        let workspace = LiveWorkspace.shared
        let browser = workspace.browse()
        precondition(browser.web.window?.isVisible == false)
        _ = try await browser.run(#"{"action":"navigate","url":"https://example.org/"}"#)
        let page = try await browser.run(#"{"action":"read","url":""}"#)
        precondition((page["excerpt"] as? String)?.contains("Travel budget") == true)
        workspace.refreshReader()
        for _ in 0..<50 where workspace.readerImage == nil { try await Task.sleep(for: .milliseconds(50)) }
        precondition(workspace.readerImage != nil && browser.web.window?.isVisible == false)
        print("PASS hidden WebKit page, text extraction and preview")
        taskScreen = .away
        liveCanvas = session.liveCanvas
        taskReply = "I’ve drafted the agenda. I’m checking the budget next."
        session.offerTimer?.cancel()
        offerTimer?.cancel()
        print("PASS isolated Canvas, Mac screenshot, app, browser, shortcut, arrow and text boundaries")
    }
}
