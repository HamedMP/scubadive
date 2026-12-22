
// Compiled by scripts/test-live-input.sh alongside the real parser and event
// builder. The only event sink is this hidden window's first responder.
private final class InputProbeView: NSView {
    override var acceptsFirstResponder: Bool { true }
    var presses = [CGKeyCode]()
    var releases = [CGKeyCode]()
    var scrolls = [CGPoint]()
    var hovers = 0

    override func mouseMoved(with event: NSEvent) {
        hovers += 1
    }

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

    fileprivate static func probeDocument() throws {
        // AX identities only. All attributes and ancestry are synthetic.
        let window = AXUIElementCreateApplication(101)
        let page = AXUIElementCreateApplication(102)
        let other = AXUIElementCreateApplication(103)
        let source = AXUIElementCreateApplication(104)
        let destination = AXUIElementCreateApplication(105)
        func bind(_ url: String = "https://design.example.org/editor", role: String = "AXGroup",
                  dialog: Bool = false, differentPage: Bool = false, native: Bool = false, protected: Bool = false) -> DocumentTarget? {
            DocumentTarget.bind(source, destination, window: window, read: { item, key in
                switch key {
                case kAXRoleAttribute:
                    if CFEqual(item, source) { return "AXImage" as NSString }
                    if CFEqual(item, destination) { return role as NSString }
                    return (native ? "AXCanvas" : "AXWebArea") as NSString
                case "AXProtectedContent" where protected && CFEqual(item, destination): return NSNumber(value: true)
                case kAXSubroleAttribute where dialog: return "AXDialog" as NSString
                case "AXURL": return url as NSString
                default: return nil
                }
            }, child: { item, _ in
                if CFEqual(item, source) { return page }
                if CFEqual(item, destination) { return differentPage ? other : page }
                return window
            })
        }
        let target = bind()
        func belongs(role: String, direct: AXUIElement? = nil) -> Bool {
            belongsToWindow(source, window, read: { _, name in
                name == kAXRoleAttribute ? role as NSString : nil
            }, child: { item, name in
                if name == kAXWindowAttribute { return direct }
                return CFEqual(item, source) ? page : window
            })
        }
        precondition(belongs(role: "AXGroup") && !belongs(role: "AXGroup", direct: other))
        precondition(!belongs(role: "AXSheet") && !belongs(role: "AXWindow"))
        precondition(bind(role: "AXTable") != nil && bind(role: "AXList") != nil)
        precondition(bind(role: "AXButton") == nil && bind(role: "AXTable", protected: true) == nil)
        precondition(target != nil && target == bind() && target != bind("https://design.example.org/home"))
        precondition(bind("https://docs.example.com/grid") != nil && bind(differentPage: true) == nil)
        precondition(bind(dialog: true) == nil && bind(role: "AXTextField") == nil && bind(role: "AXLink") == nil)
        precondition(bind(native: true) != nil && bind(differentPage: true, native: true) == nil)
        precondition(bind(protected: true) == nil && bind(native: true, protected: true) == nil)
        for url in ["http://example.org", "https://localhost", "https://192.168.1.1",
                    "https://user@example.com", "https://example.org:8080", "file:///tmp/test"] {
            precondition(bind(url) == nil)
        }

        let rect = CGRect(x: 0, y: 0, width: 1500, height: 1000)
        let display = Desktop(display: 1, bounds: rect, pixelsWide: 3000, pixelsHigh: 2000, front: getpid())
        let view = Frame(desktop: display, width: 1000, height: 1000, taken: .now)
        let path = [["x":660,"y":862], ["x":596,"y":667]]
        func drag(_ kind: String = "drag", keys: [String] = [], via: [[String:Int]] = []) throws -> Command {
            try parse([["type":kind, "keys":keys, "path":[path[0]] + via + [path[1]]]], frame: view)[0]
        }
        let custom = Control(app: "org.example.editor", role: "AXTextArea", subrole: "", title: "")
        let secure = Control(app: custom.app, role: custom.role, subrole: "AXSecureTextField", title: "")
        var browser = Control(app: "org.example.customBrowser", role: "AXWebArea",
                              subrole: "", title: "Loading", registeredBrowser: true)
        let protected = Control(app: browser.app, role: "AXTextField", subrole: "AXSecureTextField",
                                title: "", registeredBrowser: true)
        let modal = Control(app: browser.app, role: "AXSheet", subrole: "", title: "", defaultBrowser: true)
        for chord in [["command","option","up"], ["command","option","down"], ["control","tab"],
                      ["control","shift","tab"], ["command","shift","]"], ["command","shift","["]] {
            let command = try parse([["type":"keypress","keys":chord]], frame: view)[0]
            let bound = tabControl(browser, command: command)
            browser = Control(app: browser.app, role: browser.role, subrole: "", title: "Loaded", registeredBrowser: true)
            precondition(bound != nil && bound == tabControl(browser, command: command))
            precondition([custom, protected, modal].allSatisfy { tabControl($0, command: command) == nil })
        }
        let close = try parse([["type":"keypress","keys":["command","w"]]], frame: view)[0]
        precondition(tabControl(browser, command: close) == nil)
        print("PASS custom browser tab chords, title changes and excluded targets")
        for keys in [["command","f"], ["shift","tab"], ["left"], ["pagedown"], ["enter"], ["command","w"]] {
            let key = try parse([["type":"keypress", "keys":keys]], frame: view)[0]
            precondition(navigationKey(key, on: custom) == (keys != ["enter"] && keys != ["command","w"]))
            precondition(!navigationKey(key, on: secure))
        }
        let move = try drag()
        precondition(move.point == CGPoint(x: 990, y: 862))
        precondition(DocumentTarget.destination(move) == CGPoint(x: 894, y: 667))
        let excluded = try [drag("middle_drag"), drag(keys: ["shift"]), drag(via: [["x":600,"y":800]])]
        precondition(excluded.allSatisfy { DocumentTarget.destination($0) == nil })
        let speed = PointerSpeed.normal
        precondition(speed.approachTime(distance: 900, directDrag: true) <= 0.08)
        precondition(speed.dragDuration(steps: 28) == .milliseconds(140))
        precondition(PointerSpeed.fast.dragDuration(steps: 28) == .milliseconds(80))
        print("PASS single video drag, same web document or native canvas, scaled endpoints and motion budget")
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
                    case .mouseMoved:
                        precondition(route == .mouse && cg.flags.isEmpty)
                        precondition(cg.location == CGPoint(x: 639, y: 240))
                        receiver.mouseMoved(with: event)
                    case .scrollWheel:
                        precondition(route == .mouse && cg.location == CGPoint(x: 320, y: 240))
                        receiver.scrollWheel(with: event)
                    default: fatalError("Unexpected event")
                    }
                }
            }
        }

        try deliver([["type":"hover", "x":319, "y":120]])
        precondition(view.hovers == 1)
        let video = Frame(desktop: desktop, width: 1000, height: 1000, taken: .now)
        for (x,y,point) in [(0,500,CGPoint(x:0,y:240)), (999,500,CGPoint(x:639,y:240)),
                            (500,999,CGPoint(x:320,y:479)), (500,0,CGPoint(x:320,y:0))] {
            let item = try parse([["type":"hover", "x":x, "y":y]], frame:video)[0]
            precondition(item.point == point)
        }
        print("PASS buttonless AppKit hover and all four video edges")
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
        try LiveDesktop.probePointerWindow()
        try LiveDesktop.probeInput()
        try LiveDesktop.probeDocument()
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
        let commands = try parse(actions,frame:frame)
        let surface = AXUIElementCreateApplication(getpid())
        let target = Target(window: surface, element: surface,
                            info: Control(app: "org.example.browser", role: "AXWebArea",
                                          subrole: "", title: "", defaultBrowser: true),
                            label: commands[0].label, canPress: false)
        for sequence in [["left","down","left","down","left","down","left","down"],
                         ["left","down","left","down","down","left","down","left"],
                         ["right","down","right","down"],
                         ["up","left","left","up","left","down","left","down"], keys] {
            let batch = try parse(sequence.map { ["type":"keypress","keys":[$0]] }, frame:frame)
            let targets = arrowTargets(batch, on: target)
            try validateBindings(targets, batch)
            precondition(targets.allSatisfy { CFEqual($0.element, surface) })
            var changed = batch
            changed.swapAt(0, 1)
            precondition((try? validateBindings(targets, changed)) == nil)
            precondition((try? validateBindings(targets, Array(batch.dropLast()))) == nil)
        }
        print("PASS mixed arrow bindings and tamper checks")
        let start=ContinuousClock.now
        for cmd in commands {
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

extension LiveDesktop {
    // Match a foreign, offset window without querying other apps or posting
    // events. A separate process receives the local geometry on actual macOS.
    fileprivate static func probePointerWindow() throws {
        let height = NSScreen.screens.first!.frame.height
        let desktop = Desktop(display: 1, bounds: CGRect(x: 0, y: 0, width: 1440, height: height),
                              pixelsWide: 2880, pixelsHigh: Int(height * 2), front: 123456)
        let bounds = CGRect(x: 140, y: 75, width: 500, height: 300)
        let point = CGPoint(x: 180, y: 134)
        let id = 987654
        let row: [String: Any] = [kCGWindowOwnerPID as String: desktop.front, kCGWindowNumber as String: id,
            kCGWindowBounds as String: bounds.dictionaryRepresentation, kCGWindowIsOnscreen as String: true]
        func bind(_ row: [String: Any], at p: CGPoint = point) -> PointerWindow? {
            PointerWindow.bind(row, number: id, at: p, desktop: desktop)
        }
        let window = bind(row)!
        precondition(window.pid == desktop.front && window.number == id)
        precondition(bind(row, at: .zero) == nil)
        for (key, value) in [(kCGWindowOwnerPID, 4 as Any), (kCGWindowNumber, 3 as Any),
                             (kCGWindowIsOnscreen, false as Any)] {
            var changed = row
            changed[key as String] = value
            precondition(bind(changed) == nil)
        }
        func verify(_ source: CGEvent) throws {
            let event = try window.addressed(source)
            precondition(event.location == CGPoint(x: 40, y: 59))
            precondition(event.type == source.type && event.flags == source.flags)
            precondition(NSEvent(cgEvent: event)?.windowNumber == id)
            if event.type == .scrollWheel {
                for key in [CGEventField.scrollWheelEventPointDeltaAxis1, .scrollWheelEventPointDeltaAxis2] {
                    precondition(event.getIntegerValueField(key) == source.getIntegerValueField(key))
                }
            } else {
                precondition(event.getIntegerValueField(.mouseEventWindowUnderMousePointer) == Int64(id))
                precondition(event.getIntegerValueField(.mouseEventButtonNumber) == source.getIntegerValueField(.mouseEventButtonNumber))
                precondition(event.getIntegerValueField(.mouseEventClickState) == source.getIntegerValueField(.mouseEventClickState))
            }
        }
        for button in [CGMouseButton.left, .center] {
            for phase in [DragPhase.down, .move, .up] {
                try verify(dragEvent(phase, button: button, point: point, flags: .maskShift))
            }
        }
        for input in [Input.hover, .click(.left, 2), .click(.right, 1), .scroll(-12, 87)] {
            let command = Command(input: input, label: "", point: point, flags: [])
            var results = [CGEvent]()
            try emitPress(command, pid: desktop.front, sessionAuthorized: false, held: [], secure: false) {
                precondition($1 == .mouse)
                results.append($0)
            }
            precondition(!results.isEmpty)
            for event in results { try verify(event) }
        }
        print("PASS independent mouse window binding, offsets, clicks, hover, scroll and drag events")
    }
}
