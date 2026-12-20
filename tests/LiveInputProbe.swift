
// Compiled by scripts/test-live-input.sh alongside the real parser and event
// builder. The only event sink is this hidden window's first responder.
private final class InputProbeView: NSView {
    override var acceptsFirstResponder: Bool { true }
    var presses = [CGKeyCode]()
    var releases = [CGKeyCode]()
    var scrolls = [CGPoint]()

    override func keyDown(with event: NSEvent) {
        precondition(presses == releases && !event.isARepeat, "Missing release between arrows")
        presses.append(event.keyCode)
    }

    override func keyUp(with event: NSEvent) {
        releases.append(event.keyCode)
        precondition(presses == releases, "Unbalanced key events")
    }

    override func scrollWheel(with event: NSEvent) {
        scrolls.append(CGPoint(x: event.scrollingDeltaX, y: event.scrollingDeltaY))
    }
}

extension LiveDesktop {
    fileprivate static func probeVideo() throws {
        var control = Control(app: "com.apple.Safari", role: "AXButton", subrole: "",
                              title: "playback speed", source: URL(string: "https://example.org/video"))
        precondition(control.playback)
        control.source = nil
        precondition(!control.playback)
        control.source = URL(string: "http://example.org/video")
        precondition(!control.playback)
        for label in ["play now", "pay", "playback speed and subscribe", ""] {
            let item = Control(app: "com.apple.Safari", role: "AXButton", subrole: "",
                               title: label, source: URL(string: "https://example.org/video"))
            precondition(!item.playback)
        }

        // Realistic detail without capturing the user's desktop.
        let image = NSImage(contentsOfFile: "web/surface.jpg")!.cgImage(forProposedRect: nil, context: nil, hints: nil)!
        let limit = 150 * 1024
        let (_, full) = try encodeFrame(image, jpegLimit: limit, compact: false)
        let (small, quick) = try encodeFrame(image, jpegLimit: limit, compact: true)
        let decoded = NSBitmapImageRep(data: quick)!
        precondition(quick.count <= limit && quick.count < full.count)
        precondition(decoded.pixelsWide == small.width && decoded.pixelsHigh == small.height)
        print("PASS video controls and frame geometry. Standard \(full.count) bytes, Fast \(quick.count) bytes")
    }

    fileprivate static func probeBoard() throws {
        // AX identities only. All attributes and ancestry are synthetic.
        let window = AXUIElementCreateApplication(101)
        let page = AXUIElementCreateApplication(102)
        let other = AXUIElementCreateApplication(103)
        let piece = AXUIElementCreateApplication(104)
        let square = AXUIElementCreateApplication(105)
        func bind(_ url: String = "https://www.chess.com/play/computer", role: String = "AXGroup",
                  dialog: Bool = false, differentPage: Bool = false) -> BoardTarget? {
            BoardTarget.bind(piece, square, window: window, read: { item, key in
                switch key {
                case kAXRoleAttribute:
                    if CFEqual(item, piece) { return "AXImage" as NSString }
                    if CFEqual(item, square) { return role as NSString }
                    return "AXWebArea" as NSString
                case kAXSubroleAttribute where dialog: return "AXDialog" as NSString
                case "AXURL": return url as NSString
                default: return nil
                }
            }, child: { item, _ in
                if CFEqual(item, piece) { return page }
                if CFEqual(item, square) { return differentPage ? other : page }
                return window
            })
        }
        let target = bind()
        precondition(target != nil && target == bind() && target != bind("https://www.chess.com/game"))
        precondition(bind("https://lichess.org/analysis") != nil && bind(differentPage: true) == nil)
        precondition(bind(dialog: true) == nil && bind(role: "AXTextField") == nil && bind(role: "AXLink") == nil)
        precondition(bind("https://chess.com.example.org") == nil && bind("http://chess.com") == nil)

        let rect = CGRect(x: 0, y: 0, width: 1500, height: 1000)
        let display = Desktop(display: 1, bounds: rect, pixelsWide: 3000, pixelsHigh: 2000, front: getpid())
        let view = Frame(desktop: display, width: 1000, height: 1000, taken: .now)
        let path = [["x":660,"y":862], ["x":596,"y":667]]
        func drag(_ kind: String = "drag", keys: [String] = [], via: [[String:Int]] = []) throws -> Command {
            try parse([["type":kind, "keys":keys, "path":[path[0]] + via + [path[1]]]], frame: view)[0]
        }
        let move = try drag()
        precondition(move.point == CGPoint(x: 990, y: 862))
        precondition(BoardTarget.destination(move) == CGPoint(x: 894, y: 667))
        let excluded = try [drag("middle_drag"), drag(keys: ["shift"]), drag(via: [["x":600,"y":800]])]
        precondition(excluded.allSatisfy { BoardTarget.destination($0) == nil })
        let speed = PointerSpeed.normal
        precondition(speed.approachTime(distance: 900, board: true) <= 0.08)
        precondition(speed.boardDuration(steps: 28) == .milliseconds(140))
        precondition(PointerSpeed.fast.boardDuration(steps: 28) == .milliseconds(80))
        print("PASS single video drag, same chess document, scaled endpoints and motion budget")
    }

    fileprivate static func probeInput() throws {
        let rect = CGRect(x: 0, y: 0, width: 640, height: 480)
        let desktop = Desktop(display: 1, bounds: rect, pixelsWide: 1280, pixelsHigh: 960, front: getpid())
        let frame = Frame(desktop: desktop, width: 320, height: 240, taken: .now)
        let window = NSWindow(contentRect: rect, styleMask: .borderless, backing: .buffered, defer: false)
        let view = InputProbeView(frame: rect)
        window.contentView = view
        precondition(window.makeFirstResponder(view) && window.firstResponder === view)

        func deliver(_ actions: [[String: Any]]) throws {
            for command in try parse(actions, frame: frame) {
                try emitPress(command, pid: getpid(), sessionAuthorized: false, held: [], secure: false) { cg, route in
                    guard let event = NSEvent(cgEvent: cg), let receiver = window.firstResponder
                    else { fatalError("Missing native event or receiver") }
                    switch event.type {
                    case .keyDown, .keyUp:
                        precondition(route == .application(getpid()) && cg.flags.isEmpty)
                        if event.type == .keyDown { receiver.keyDown(with: event) }
                        else { receiver.keyUp(with: event) }
                    case .scrollWheel:
                        precondition(route == .mouse && cg.location == CGPoint(x: 320, y: 240))
                        receiver.scrollWheel(with: event)
                    default: fatalError("Unexpected event")
                    }
                }
            }
        }

        let keys = ["arrowup", "left", "right", "down", "down arrow", "arrow left", "right_arrow"]
        try deliver(keys.map { ["type": "keypress", "keys": [$0]] })
        precondition(view.presses == [126, 123, 124, 125, 125, 123, 124] && view.presses == view.releases)
        for dy in [180, -180] {
            try deliver([["type": "scroll", "keys": [String](), "x": 160, "y": 120,
                          "scroll_x": 0, "scroll_y": dy]])
        }
        precondition(view.scrolls.count == 2 && view.scrolls.allSatisfy { $0.x == 0 }
                     && view.scrolls[0].y < 0 && view.scrolls[1].y > 0, "Unexpected scroll direction")
        print("PASS AppKit received seven balanced arrows and both scroll directions at the scaled location")
    }
}

@main @MainActor private struct LiveInputProbe {
    static func main() async throws {
        _ = NSApplication.shared
        let desktop = LiveDesktop()
        var yields = 0
        desktop.watchInput(includeMotion: true) { yields += 1 }
        // Exercise the local monitor synchronously without moving the real pointer.
        func motion(source: pid_t) {
            let cg = CGEvent(mouseEventSource: nil, mouseType: .mouseMoved,
                             mouseCursorPosition: CGPoint(x: 35, y: 40), mouseButton: .left)!
            cg.setIntegerValueField(.eventSourceUnixProcessID, value: Int64(source))
            NSApp.sendEvent(NSEvent(cgEvent: cg)!)
        }
        motion(source: getpid())
        precondition(yields == 0)
        motion(source: 0)
        precondition(yields == 1 && desktop.userBusy)
        desktop.endSession()
        motion(source: 0)
        precondition(yields == 1)
        print("PASS mouse movement yields, ignores self and stops monitoring at session end")
        try LiveDesktop.probeInput()
        try LiveDesktop.probeBoard()
        try LiveDesktop.probeVideo()
        try await LiveDesktop.testPage()
    }
}

import WebKit
extension LiveDesktop {
    // A real WebKit document checks DOM key identities and duplicates. Events
    // are sent directly to the fixture. The app never posts to the desktop.
    fileprivate static func testPage() async throws {
        let rect=CGRect(x:0,y:0,width:640,height:480)
        let win=NSWindow(contentRect:rect,styleMask:.borderless,backing:.buffered,defer:false)
        let config=WKWebViewConfiguration()
        config.websiteDataStore = .nonPersistent()
        let web=WKWebView(frame:rect,configuration:config)
        win.contentView=web
        web.loadHTMLString("""
        <body><button id="test">Focus</button>
        <script>window.pressed=[];window.released=[];test.focus();
        addEventListener("keydown",e=>{pressed.push(e.key);e.preventDefault()});
        addEventListener("keyup",e=>{released.push(e.key);e.preventDefault()})</script></body>
        """,baseURL:nil)
        for _ in 0..<100 {
            try await Task.sleep(for:.milliseconds(50))
            if !web.isLoading { break }
        }
        guard win.makeFirstResponder(web), let sink = win.firstResponder else {print("No responder");exit(1)}
        let desktop = Desktop(display:1,bounds:rect,pixelsWide:640,pixelsHigh:480,front:getpid())
        let frame=Frame(desktop:desktop,width:640,height:480,taken:.now)
        let keys=["left","up","right","down","down","left","up","right"]
        var speech = LiveDirections()
        let moves = ["Play left, up, ri","ght, down, down, left, up, right."].flatMap {
            speech.receive(["type":"session.input_transcript.delta", "delta":$0])
        }
        precondition(moves == keys)
        let actions:[[String:Any]]=moves.map{ ["type":"keypress","keys":[$0]] }
        let start=ContinuousClock.now
        for cmd in try parse(actions,frame:frame) {
            try emitPress(cmd,pid:getpid(),sessionAuthorized:false,held:[],secure:false) { cg,route in
                guard route == .application(getpid()), let event = NSEvent(cgEvent: cg) else { fatalError() }
                if event.type == .keyDown { sink.keyDown(with:event) } else { sink.keyUp(with:event) }
            }
            try await Task.sleep(for:.milliseconds(55))
        }
        let pressed=try await web.evaluateJavaScript("window.pressed") as? [String]
        let released=try await web.evaluateJavaScript("window.released") as? [String]
        let ok = pressed == keys.map { "Arrow" + $0.capitalized } && pressed == released
        precondition(ok, "WebKit received incorrect arrow keys")
        print("PASS WebKit received eight arrow pairs in order", start.duration(to: .now))

        // A follow-up Return must reach the focused composer once, without
        // changing its draft. The local page has no form or network sink.
        _ = try await web.evaluateJavaScript("""
        window.sent = [];
        const draft = document.createElement('textarea');
        document.body.appendChild(draft);
        draft.value = "what's the latest status";
        draft.addEventListener('keydown', e => {
            if (e.key === 'Enter') { e.preventDefault(); sent.push(draft.value); }
        });
        draft.focus();
        """)
        var wire = LiveProtocol(desktop: true, memory: false, behavior: .init(approvals: .handsFree), streamInputs: true)
        let item: [String: Any] = ["type": "function_call", "name": "mac_desktop", "call_id": "return",
            "arguments": #"{"frame_id":0,"actions":[{"type":"keypress","keys":["enter"]}]}"#]
        let event: [String: Any] = ["type": "response.event", "delegation_id": "prompt",
            "event": ["type": "response.output_item.done", "item": item]]
        for _ in 0..<2 {
            guard case .desktop(_, 0, let batch)? = try wire.call(event) else { continue }
            for command in try parse(batch, frame: frame) {
                try emitPress(command, pid: getpid(), sessionAuthorized: false, held: [], secure: false) { cg, route in
                    guard route == .application(getpid()), let event = NSEvent(cgEvent: cg) else { fatalError() }
                    if event.type == .keyDown { sink.keyDown(with: event) } else { sink.keyUp(with: event) }
                }
            }
        }
        let sent = try await web.evaluateJavaScript("window.sent") as? [String]
        precondition(sent == ["what's the latest status"])
        print("PASS focused WebKit draft received one Enter across duplicate delivery")
    }
}
