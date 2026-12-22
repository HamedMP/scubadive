
// Appended to LiveHUD.swift for the preview build only.
import Carbon.HIToolbox
enum PreviewKeyStore: LiveKeyStore {
    static let presence = LiveKeychain.Presence.saved
    static func save(_ value: String) throws { fatalError("Unexpected save") }
    static func load() throws -> String { fatalError("Unexpected read") }
    static func forget() throws { fatalError("Unexpected delete") }
}

@main @MainActor struct MacPreviews {
    nonisolated static var assistant: Bool { CommandLine.arguments.contains("--assistant") }

    static func main() async throws {
        DiveStyle.register()
        _ = NSApplication.shared
        guard let url = Bundle.main.url(forResource: "LiveMask", withExtension: "png"),
              NSImage(contentsOf: url)?.isValid == true else { throw CocoaError(.fileReadCorruptFile) }
        let live = LiveSession.shared
        let home = ScubadiveHome.shared
        let pages: [(ScubadiveHome.Page, String)] = assistant ? [(.settings, "mac-settings")]
            : [(.live, "live"), (.guide, "guide"), (.phone, "phone"), (.history, "history"), (.settings, "settings")]
        for (page, name) in pages {
            home.page = page
            let root = HomeView(home: home, session: .shared, live: live, access: home.access)
            try await save(root, name: name, width: 920, height: 640)
        }
        guard !assistant else { return }
        try NotchLayout.selfTest()
        LiveHUD.checkCaptionPlacement()
        try await LiveHUD.shared.checkCallControls()
        try LiveDesktop.renderPointerSamples()
        try await checkDraft(live)
        for origin in [CGPoint.zero, CGPoint(x: -1440, y: -200)] {
            let frame = CGRect(origin: origin, size: CGSize(width: 1440, height: 900))
            for x in [frame.minX, frame.minX + 22, frame.minX + 23, frame.midX, frame.maxX - 1] {
                for y in [frame.minY, frame.midY, frame.maxY - 18] {
                    let caret = CGRect(x: x, y: y, width: 1, height: 18)
                    guard let badge = HandoffLayout.badge(at: caret, visible: frame) else {
                        fatalError("Missing caret marker")
                    }
                    let mark = HandoffLayout.mark(at: caret, visible: frame)
                    precondition(frame.contains(mark) && !mark.intersects(caret))
                    let input = HandoffLayout.inlineInput(at: caret, visible: frame)
                    precondition(frame.contains(input) && input.minX == caret.minX)
                    if caret.minX >= frame.minX + 23 {
                        precondition(mark.maxX == caret.minX - 1)
                        if y == frame.midY { precondition(mark.midY == caret.midY) }
                    } else {
                        precondition(mark.minY > caret.maxY || mark.maxY < caret.minY)
                    }
                    for size in [CGSize(width: 92, height: 24), CGSize(width: 108, height: 26), CGSize(width: 246, height: 50)] {
                        guard let bubble = HandoffLayout.badge(at: caret, visible: frame, size: size) else { fatalError() }
                        precondition(frame.contains(bubble) && !bubble.intersects(caret) && !bubble.intersects(mark))
                    }
                    precondition(frame.contains(badge) && !badge.intersects(caret))
                    for selected in [true, false] {
                        let composer = HandoffLayout.composer(at: caret.origin, selection: selected, visible: frame)
                        precondition(frame.contains(composer) && !composer.intersects(caret))
                    }
                }
            }
        }
        precondition(LiveHandoff.allowedAttribute("AXSubrole", "AXSearchField"))
        precondition(!LiveHandoff.allowedAttribute("AXSubrole", "AXSecureTextField"))
        precondition(!LiveHandoff.allowedAttribute("AXProtectedContent", true))
        precondition(!LiveHandoff.allowedAttribute("AXSubrole", "AXUnknown"))
        print("PASS caret and composer placement on two displays")
        try await save(LivePrivacy(live: live).environment(\.colorScheme, .dark).background(OceanBackdrop().overlay(Color.black.opacity(0.45))),
                       name: "privacy", width: 640, height: 556)
        try await save(CursorTourView(stage: .welcome, key: LiveShortcut.handoff.standard, enabled: true, available: true,
                                     advance: {}, setup: {}, close: {}), name: "tour-welcome", width: 580, height: 300)
        try await save(CursorTourView(stage: .practice, key: LiveShortcut.handoff.standard, enabled: true, available: true,
                                     advance: {}, setup: {}, close: {}), name: "tour-practice", width: 404, height: 212)
        if let layout = NotchLayout(screen: CGRect(x: 0, y: 0, width: 1440, height: 900), inset: 36,
                                    left: CGRect(x: 0, y: 864, width: 630, height: 36),
                                    right: CGRect(x: 810, y: 864, width: 630, height: 36)) {
            let state = NotchState()
            let notch = NotchView(layout: layout, state: state, live: live)
            try await save(notch.background(OceanBackdrop()), name: "notch-idle", width: 420, height: 80)
            state.expanded = true
            try await save(notch.background(OceanBackdrop()), name: "notch-open", width: 420, height: 130)
            let phone = PhoneLive(port: 0, readSavedKey: { fatalError("Unexpected key read") })
            let call = LiveSession.previewPhone(phone)
            try await save(NotchView(layout: layout, state: state, live: call).background(OceanBackdrop()),
                           name: "notch-phone", width: 420, height: 130)
            withExtendedLifetime(phone) {}
            try await save(IPhoneSetup().environment(\.colorScheme, .dark), name: "phone-developer", width: 458, height: 420)
        }
        try await save(example(live, composing: true), name: "handoff-progress", width: 256, height: 80)
        try await save(CursorTourView(stage: .welcome, key: LiveShortcut.handoff.standard, enabled: false, available: false,
                                     advance: {}, setup: {}, close: {}), name: "tour-first", width: 580, height: 300)
        for (selection, name, height) in [("", "handoff", 50), ("Let’s move the launch review to Thursday.", "handoff-selection", 148)] {
            let editor = HandoffView(live: live, selection: selection, hint: "")
            try await save(editor.environment(\.colorScheme, selection.isEmpty ? .light : .dark),
                           name: name, width: selection.isEmpty ? 246 : 342, height: CGFloat(height))
        }
        let domain = "dev.scubadive.test.shortcuts." + UUID().uuidString
        let store = UserDefaults(suiteName: domain)!
        defer { store.removePersistentDomain(forName: domain) }
        var keys = LiveBindings(defaults: store)
        precondition(keys[.handoff] == LiveKey(kVK_ANSI_S, controlKey))
        precondition(keys[.start] == LiveKey(kVK_Space, controlKey))
        let original = keys
        precondition(keys.assign(keys[.stop], to: .handoff) != nil)
        precondition(keys.assign(LiveKey(kVK_ANSI_B, shiftKey), to: .start) != nil)
        precondition(keys == original)
        store.set(true, forKey: "live.shortcuts.alternateStart")
        precondition(LiveBindings(defaults: store)[.start] == LiveKey(kVK_Space, controlKey | optionKey))
        for (index, action) in LiveShortcut.allCases.enumerated() {
            let code = [kVK_ANSI_B, kVK_ANSI_R, kVK_ANSI_T, kVK_F8][index]
            let input = NSEvent.keyEvent(with: .keyDown, location: .zero, modifierFlags: [.option, .command, .shift],
                timestamp: 0, windowNumber: 0, context: nil, characters: "", charactersIgnoringModifiers: "",
                isARepeat: false, keyCode: UInt16(code))!
            let key = LiveKey(input)
            precondition(key == LiveKey(code, optionKey | cmdKey | shiftKey))
            precondition(keys.assign(key, to: action) == nil)
        }
        keys.save(to: store)
        precondition(LiveBindings(defaults: store) == keys)
        original.save(to: store)
        precondition(LiveBindings(defaults: store) == original)
        print("PASS shortcut capture, defaults, conflicts, migration and preferences")
        try await save(Form { LiveShortcutSettings() }.formStyle(.grouped), name: "shortcuts", width: 650, height: 610)
        try await save(MeetingsExample(), name: "meetings", width: 800, height: 500)
        live.checkPrewarming()
        try await live.checkBrowserGoal()
        live.checkDelayedResponse()
        try await live.checkPhoneClickReview()
        live.previewReply()
        let bubble = VStack(spacing: 0) {
            ModeBubble(live: live).frame(width: 80, height: 72).padding(.bottom, FloatingComposer.voiceOffset - 72).zIndex(1)
            FloatingComposer(live: live).frame(width: FloatingComposer.panelWidth, height: 44)
            LiveCaptions(live: live).frame(width: 440, height: 100, alignment: .top)
        }
        .frame(width: 550, height: 262)
        .background(OceanBackdrop()).clipped().environment(\.colorScheme, .dark)
        try await save(bubble, name: "mac-bubble", width: 550, height: 262)

        live.previewWork(true)
        try await save(bubble, name: "mac-working", width: 550, height: 262)
        if ProcessInfo.processInfo.environment["SCUBA_MOTION_PREVIEW"] == "1" {
            try await recordBubble(bubble)
        }
        live.previewWork(false)
        let page = LiveCanvas(title: "Weekend by the sea", text: "Catch the 8:15 train to the coast.",
                              style: .checklist, items: ["Pack a mask and fins", "Download the tide chart",
                                                        "Bring a dry bag", "Charge the camera"], drawing: [])
        let note = LiveCanvasView(canvas: page, close: {}, clear: {}, resize: {}, export: { _, _ in })
        try await save(note, name: "canvas", width: 345, height: 358)

        live.previewHandoff()
        let size = FloatingComposer.compactSize
        try await save(FloatingComposer(live: live).background(OceanBackdrop()), name: "handoff-mini", width: size.width, height: size.height)
        live.previewHandoff(writing: false)
        try await save(FloatingComposer(live: live).background(OceanBackdrop()), name: "handoff-ready", width: size.width, height: size.height)
        live.previewOffer()
        try await save(TaskScreenView(live: live), name: "task-offer", width: 610, height: 48)
        try await live.checkTaskScreen()
        try await save(TaskScreenView(live: live), name: "task-screen", width: 620, height: 388)
        live.checkBringBack()
        LiveRTC.checkWorkspacePause()
    }

    private static func checkDraft(_ live: LiveSession) async throws {
        let draft = HandoffDraft()
        let editor = HandoffView(live: live, selection: "", hint: "", inline: true, draft: draft)
        let host = NSHostingView(rootView: editor)
        host.sizingOptions = []
        let panel = NSPanel(contentRect: NSRect(x: 0, y: 0, width: 108, height: 26),
                            styleMask: [.borderless, .nonactivatingPanel], backing: .buffered, defer: false)
        panel.ignoresMouseEvents = true
        panel.contentView = host
        defer { draft.submit = nil; panel.contentView = nil }
        host.layoutSubtreeIfNeeded()
        try await Task.sleep(for: .milliseconds(50))
        precondition(draft.focus())
        guard let input = panel.firstResponder as? NSTextView else { fatalError("Missing Mac field editor") }
        input.insertText("C", replacementRange: NSRange(location: 0, length: 0))
        panel.ignoresMouseEvents = false
        panel.setContentSize(NSSize(width: 246, height: 50))
        try await Task.sleep(for: .milliseconds(80))
        precondition(panel.firstResponder === input && draft.text == "C")
        input.insertText("afé", replacementRange: NSRange(location: 1, length: 0))
        try await Task.sleep(for: .milliseconds(80))
        precondition(draft.text == "Café" && draft.field.stringValue == draft.text)
        var sends = 0
        draft.submit = { sends += 1 }
        input.doCommand(by: #selector(NSResponder.insertNewline(_:)))
        precondition(sends == 1)
        print("PASS native handoff field, first character, resize, Unicode and Return")
    }

    private static func example(_ live: LiveSession, composing: Bool = false) -> some View {
        let visible = CGRect(x: 0, y: 0, width: 256, height: 80)
        let caret = CGRect(x: 42, y: 31, width: 1, height: 18)
        let mark = HandoffLayout.mark(at: caret, visible: visible)
        let input = HandoffLayout.inlineInput(at: caret, visible: visible)
        return ZStack(alignment: .topLeading) {
            Color.black
            RoundedRectangle(cornerRadius: 22).fill(Color(white: 0.13)).frame(width: 240, height: 42).offset(x: 8, y: 19)
            Text("Message").foregroundStyle(.secondary).font(.system(size: 15)).offset(x: 46, y: 30)
            Rectangle().fill(.white).frame(width: caret.width, height: caret.height)
                .offset(x: caret.minX, y: visible.height - caret.maxY)
            CaretMask().frame(width: mark.width, height: mark.height)
                .offset(x: mark.minX, y: visible.height - mark.maxY)
            if composing {
                HandoffView(live: live, selection: "", hint: "", inline: true)
                    .frame(width: input.width, height: input.height)
                    .offset(x: input.minX, y: visible.height - input.maxY)
            }
        }.environment(\.colorScheme, .dark)
    }

    // Record only the synthetic panel. Never read the desktop or microphone.
    private static func recordBubble(_ view: some View) async throws {
        let host = NSHostingView(rootView: view)
        let window = NSWindow(contentRect: NSRect(x: 0, y: 0, width: 550, height: 262),
                              styleMask: .borderless, backing: .buffered, defer: false)
        window.contentView = host
        defer { window.contentView = nil }
        let folder = URL(fileURLWithPath: "target/previews/motion")
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        try await Task.sleep(for: .milliseconds(500))
        let start = ContinuousClock.now
        for frame in 0..<108 {
            try await Task.sleep(until: start.advanced(by: .seconds(Double(frame) / 30)), clock: .continuous)
            host.layoutSubtreeIfNeeded()
            guard let rep = host.bitmapImageRepForCachingDisplay(in: host.bounds) else {
                throw CocoaError(.fileReadCorruptFile)
            }
            host.cacheDisplay(in: host.bounds, to: rep)
            guard let bytes = rep.representation(using: .jpeg, properties: [.compressionFactor: 0.97]) else {
                throw CocoaError(.fileReadCorruptFile)
            }
            try bytes.write(to: folder.appendingPathComponent(String(format: "%03d.jpg", frame)))
        }
    }

    private static func save(_ view: some View, name: String, width: CGFloat, height: CGFloat) async throws {
        let host = NSHostingView(rootView: view.frame(width: width, height: height))
        let window = NSWindow(contentRect: NSRect(x: 0, y: 0, width: width, height: height),
                              styleMask: .borderless, backing: .buffered, defer: false)
        window.backgroundColor = .clear
        window.isOpaque = false
        window.contentView = host
        defer { window.contentView = nil }
        try await Task.sleep(for: .milliseconds(900))
        host.layoutSubtreeIfNeeded()
        guard let rep = host.bitmapImageRepForCachingDisplay(in: host.bounds) else {
            throw CocoaError(.fileReadCorruptFile)
        }
        host.cacheDisplay(in: host.bounds, to: rep)
        guard let png = rep.representation(using: .png, properties: [:]), png.count > 1024 else {
            throw CocoaError(.fileReadCorruptFile)
        }
        try png.write(to: URL(fileURLWithPath: "target/previews/" + name + ".png"))
    }
}


// Fictional data with preset targets. Render through the same transparent
// drawing view used during Live, without capturing a personal calendar.
private struct MeetingsExample: View {
    private let days = ["Mon", "Tue", "Wed", "Thu", "Fri"]
    private let counts = [3, 5, 8, 2, 4]
    private let coral = CanvasPaint(rawValue: "#FF562F")!
    private var marks: [LiveCanvas.Mark] {
        [.init(kind: .path, color: coral, x: 0, y: 0, x2: 0, y2: 0, label: "", width: 0.8,
               vector: CanvasPath("M53 14 C43 10 40 22 42 39 Q43 56 51 55 C61 54 60 16 53 14 Q50 13 48 14")),
         .init(kind: .path, color: coral, x: 0, y: 0, x2: 0, y2: 0, label: "", width: 0.75,
               vector: CanvasPath("M78 14 Q69 11 61 19 M61 16 L61 19 L65 19"))]
    }
    var body: some View {
        ZStack(alignment: .topLeading) {
            Color.white
            Text("Meetings this week").font(.system(size: 34, weight: .bold, design: .rounded))
                .offset(x: 52, y: 38)
            ForEach(0..<5, id: \.self) { i in
                Rectangle().fill(Color.diveInk.opacity(0.10)).frame(width: 700, height: 1)
                    .offset(x: 50, y: CGFloat(396 - i * 58))
            }
            HStack(alignment: .bottom, spacing: 0) {
                ForEach(0..<5, id: \.self) { i in
                    VStack(spacing: 10) {
                        Text(String(counts[i])).font(.system(size: 27, weight: .bold, design: .rounded))
                        RoundedRectangle(cornerRadius: 13).fill(i == 2 ? Color.blue : Color.cyan.opacity(0.48))
                            .frame(width: 72, height: CGFloat(counts[i] * 29))
                        Text(days[i]).font(.system(size: 23, weight: .medium, design: .rounded))
                    }.frame(width: 140)
                }
            }.frame(height: 434, alignment: .bottom).offset(x: 50)
            CanvasSketch(marks: marks, fullDisplay: true)
        }.foregroundStyle(Color.diveInk).environment(\.colorScheme, .light)
    }
}

extension LiveHUD {
    static func checkCaptionPlacement() {
        let display = CGRect(x: -1280, y: -100, width: 1280, height: 800)
        let area = CGRect(x: -1280, y: -100, width: 1280, height: 660)
        let preferred = CGRect(x: -860, y: 424, width: 440, height: 136)
        let left = CGRect(x: -1280, y: -100, width: 800, height: 800)
        let cursor = CGPoint(x: -640, y: 500)
        let byWindows = CaptionSpace.choose(preferred: preferred, area: area, screen: display,
                                            pointer: cursor, grid: nil, windows: [left])
        precondition(area.contains(byWindows) && !left.intersects(byWindows))
        var buffer: CVPixelBuffer?
        let status = CVPixelBufferCreate(nil, 1280, 800, kCVPixelFormatType_420YpCbCr8BiPlanarVideoRange, nil, &buffer)
        guard status == kCVReturnSuccess, let buffer else { fatalError("Missing video fixture") }
        CVPixelBufferLockBaseAddress(buffer, [])
        let base = CVPixelBufferGetBaseAddressOfPlane(buffer, 0)!.assumingMemoryBound(to: UInt8.self)
        let stride = CVPixelBufferGetBytesPerRowOfPlane(buffer, 0)
        // Simulate dense text in the upper half of a full-screen window.
        for y in 0..<800 {
            for x in 0..<1280 { base[y * stride + x] = y < 400 && x % 4 < 2 ? 235 : 16 }
        }
        CVPixelBufferUnlockBaseAddress(buffer, [])
        let space = CaptionSpace(buffer)!
        let byVideo = CaptionSpace.choose(preferred: preferred, area: area, screen: display,
                                         pointer: cursor, grid: space, windows: [display])
        precondition(area.contains(byVideo) && byVideo.maxY <= display.midY)
        print("PASS caption placement avoids busy video, foreground windows and pointer on an offset display")
    }

    func checkCallControls() async throws {
        let live = LiveSession.shared
        live.previewReply()
        launcherEnabled = true
        placement = .bubble
        show()
        defer { suspend(); hide() }
        guard let bubble, let controls else { fatalError("Missing HUD") }
        let outside = CGPoint(x: bubble.frame.minX - 200, y: bubble.frame.minY - 180)
        func hover(_ point: CGPoint, _ now: Double) {
            updateControls(controls, bubble: bubble, at: point, now: now)
        }
        lastControlHover = nil
        hover(outside, 1)
        precondition(bubble.isVisible && !controls.isVisible)
        hover(CGPoint(x: bubble.frame.midX + 28, y: bubble.frame.midY + 5), 2)
        precondition(controls.isVisible)
        hover(outside, 2.1)
        precondition(controls.isVisible)
        hover(CGPoint(x: controls.frame.midX, y: controls.frame.midY), 2.2)
        hover(outside, 2.6)
        precondition(!controls.isVisible)
        controls.typing = true
        controls.makeKeyAndOrderFront(nil)
        hover(outside, 3)
        precondition(controls.isVisible)
        releaseComposer()
        controls.typing = false
        hover(outside, 4)
        precondition(!controls.isVisible)
        let board = NSPasteboard.withUniqueName()
        defer { board.releaseGlobally() }
        guard let image = try await captureControls(), Self.copyControls(image, to: board),
              let png = board.data(forType: .png), let bitmap = NSBitmapImageRep(data: png) else { fatalError("Missing clipboard PNG") }
        try png.write(to: URL(fileURLWithPath: "target/previews/call-controls.png"))
        var blue = 0, white = 0
        for y in 0..<bitmap.pixelsHigh {
            for x in 0..<bitmap.pixelsWide {
                guard let c = bitmap.colorAt(x: x, y: y)?.usingColorSpace(.deviceRGB), c.alphaComponent > 0.8 else { continue }
                let px = x * 294 / bitmap.pixelsWide, py = y * 124 / bitmap.pixelsHigh
                if py < 66 && c.blueComponent > 0.5 && c.blueComponent > c.redComponent + 0.1 { blue += 1 }
                if py > 74 && px > 48 && px < 151 && c.redComponent > 0.85 { white += 1 }
            }
        }
        precondition(blue > 250 && white > 50, "Missing drop or bar lettering")
        print("PASS hidden call bar, border hover, crossing, focus, leave and clipboard bubble plus label")
    }
}
