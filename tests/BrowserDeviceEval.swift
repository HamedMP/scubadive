
// Appended to LiveSession only by eval-live-browser.sh. Run on a logged-in
// test Mac with an idle desktop. Never connect to a Live project or play a move.
extension LiveSession {
    fileprivate func evaluateBrowser() async throws {
        guard desktopReady else { throw EvalError("Need an unlocked Mac and existing Scubadive control permissions") }
        let workspace = LiveWorkspace.shared
        let ns = NSWorkspace.shared
        let before = ns.frontmostApplication
        guard let browser = LiveApp.pageBrowser(front: before) else { throw EvalError("No HTTPS browser") }
        phase = .talking
        allowDesktop = true
        textMode = false
        wire = LiveProtocol(desktop: true, memory: false, behavior: .init(approvals: .handsFree), streamInputs: true)
        workspace.present(LiveCanvas(title: "Browser check", text: "Opening 2048", style: .numbered, items: [], drawing: []))
        defer { workspace.clear(); desktop.endSession() }
        try await Task.sleep(for: .milliseconds(300))
        guard ns.frontmostApplication?.processIdentifier == before?.processIdentifier, NSApp.keyWindow == nil else { throw EvalError("Focus changed while presenting Canvas") }
        let start = ContinuousClock.now
        for fragment in ["Cool. Awesome. Uh, ", "let’s go to 20", "48 game "] {
            handle(["type": "session.input_transcript.delta", "delta": fragment])
        }
        await shortcutTask?.value
        await command?.value
        guard directions.ownsTurn, spoken == "Sent 2048 to your browser." else { throw EvalError("Local voice shortcut missed") }
        let tab: JSON = ["type": "keypress", "keys": ["command", "option", "down"]]
        // A foreground app and window title can precede a usable web area.
        // Confirm the expected origin twice on the same accessible element.
        while start.duration(to: .now) < .seconds(15) {
            try await Task.sleep(for: .milliseconds(150))
            guard let front = ns.frontmostApplication,
                  front.bundleURL?.standardizedFileURL == browser.standardizedFileURL,
                  workspace.canvasVisible, NSApp.keyWindow == nil else { throw EvalError("Browser lost focus") }
            guard let focus = desktop.gameFocus(),
                  desktop.prepareTab(tab, in: front.processIdentifier) != nil else { continue }
            try await Task.sleep(for: .milliseconds(150))
            let arrow: JSON = ["type": "keypress", "keys": ["left"]]
            guard desktop.prepareWebArrows([arrow], gamePage: LiveDirections.gamePage,
                                           validateOnly: true, matching: focus) != nil else { continue }
            print("PASS Canvas, focused 2048 page, tab and arrow targets", start.duration(to: .now))
            return
        }
        throw EvalError("No stable, playable 2048 page in the active browser")
    }
}

private struct EvalError: Error, CustomStringConvertible {
    let description: String
    init(_ message: String) { description = message }
}

@main @MainActor private struct BrowserDeviceEval {
    static func main() async {
        _ = NSApplication.shared
        do { try await LiveSession.shared.evaluateBrowser() }
        catch { print("FAIL", error); exit(1) }
    }
}
