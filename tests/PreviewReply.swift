
extension LiveSession {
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
        response("old", "response.created")
        precondition(session.working)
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
        print("PASS cancelled shortcut, timeout recovery, stale tools and completion isolation")
    }

    func previewReply() {
        phase = .talking
        textMode = false
        readMode = true
        status = "Listening"
        spoken = "I circled the fish on your screen."
    }
}
