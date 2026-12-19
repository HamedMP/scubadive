
// Appended to LiveHUD.swift for the preview build only.
enum PreviewKeyStore: LiveKeyStore {
    static let presence = LiveKeychain.Presence.saved
    static func save(_ value: String) throws { fatalError("Unexpected save") }
    static func load() throws -> String { fatalError("Unexpected read") }
    static func forget() throws { fatalError("Unexpected delete") }
}

@main @MainActor struct MacPreviews {
    nonisolated static var assistant: Bool { CommandLine.arguments.contains("--assistant") }

    static func main() async throws {
        _ = NSApplication.shared
        guard let url = Bundle.main.url(forResource: "LiveMask", withExtension: "png"),
              NSImage(contentsOf: url)?.isValid == true else { throw CocoaError(.fileReadCorruptFile) }
        let live = LiveSession.shared
        let home = ScubadiveHome.shared
        let pages: [(ScubadiveHome.Page, String)] = assistant ? [(.settings, "mac-settings")]
            : [(.phone, "phone"), (.history, "history"), (.settings, "settings")]
        for (page, name) in pages {
            home.page = page
            let root = HomeView(home: home, session: .shared, live: live, access: home.access)
            try await save(root, name: name, width: 920, height: 640)
        }
        guard !assistant else { return }
        for origin in [CGPoint.zero, CGPoint(x: -1440, y: -200)] {
            let frame = CGRect(origin: origin, size: CGSize(width: 1440, height: 900))
            for x in [frame.minX, frame.midX, frame.maxX - 1] {
                for y in [frame.minY, frame.midY, frame.maxY - 18] {
                    let caret = CGRect(x: x, y: y, width: 1, height: 18)
                    guard let badge = HandoffLayout.badge(at: caret, visible: frame) else {
                        fatalError("Missing caret marker")
                    }
                    precondition(frame.contains(badge) && !badge.intersects(caret))
                    for selected in [true, false] {
                        let composer = HandoffLayout.composer(at: caret.origin, selection: selected, visible: frame)
                        precondition(frame.contains(composer) && !composer.intersects(caret))
                    }
                }
            }
        }
        print("PASS caret and composer placement on two displays")
        for (selection, name, height) in [("", "handoff", 84), ("Let’s move the launch review to Thursday.", "handoff-selection", 172)] {
            let editor = HandoffView(live: live, selection: selection, hint: "")
            try await save(editor.environment(\.colorScheme, selection.isEmpty ? .light : .dark),
                           name: name, width: 404, height: CGFloat(height))
        }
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

        let page = LiveCanvas(title: "Weekend by the sea", text: "Catch the 8:15 train to the coast.",
                              style: .checklist, items: ["Pack a mask and fins", "Download the tide chart",
                                                        "Bring a dry bag", "Charge the camera"], drawing: [])
        let note = LiveCanvasView(canvas: page, close: {}, clear: {}, resize: {}, export: { _, _ in })
        try await save(note, name: "canvas", width: 345, height: 358)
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
        guard let png = rep.representation(using: .png, properties: [:]), png.count > 4096 else {
            throw CocoaError(.fileReadCorruptFile)
        }
        try png.write(to: URL(fileURLWithPath: "target/previews/" + name + ".png"))
    }
}
