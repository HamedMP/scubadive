import AppKit
import WebKit
import SwiftUI
import UniformTypeIdentifiers

private final class CanvasPanel: NSPanel {
    override var canBecomeKey: Bool { true }
    var dismiss: (() -> Void)?

    override func cancelOperation(_ sender: Any?) { dismiss?() }
    override func performClose(_ sender: Any?) { dismiss?() }
    override func performKeyEquivalent(with event: NSEvent) -> Bool {
        if event.modifierFlags.intersection(.deviceIndependentFlagsMask) == .command,
           event.charactersIgnoringModifiers == "w", attachedSheet == nil {
            dismiss?()
            return true
        }
        return super.performKeyEquivalent(with: event)
    }
}

/// The note and the browser belong to Scubadive. Presenting either must not
/// activate another application or send keyboard events to the foreground.
@MainActor final class LiveWorkspace: NSObject, ObservableObject {
    static let shared = LiveWorkspace()
    @Published private(set) var canvas: LiveCanvas?
    @Published private(set) var restoreFrame: NSRect?
    private var note: NSPanel?
    private var page: NSPanel?
    private var browser: LiveBrowser?
    private var backgrounded = false
    private var separate = false
    private var restoreReader = false
    private var restoreNote = false
    @Published private(set) var readerImage: NSImage?
    private var snapshot: Task<Void, Never>?

    func separateScreen() -> Bool {
        guard !separate, note?.attachedSheet == nil else { return false }
        separate = true
        restoreNote = canvasVisible
        restoreReader = page?.isVisible == true
        if restoreNote { note?.orderOut(nil) }
        page?.orderOut(nil)
        refreshReader()
        return true
    }

    func refreshReader() {
        snapshot?.cancel()
        readerImage = nil
        guard separate, let browser else { return }
        snapshot = Task { [weak self] in
            let config = WKSnapshotConfiguration()
            config.snapshotWidth = 720
            let image = try? await browser.web.takeSnapshot(configuration: config)
            guard !Task.isCancelled, let self, separate, self.browser === browser else { return }
            readerImage = image
        }
    }

    func bringBack() {
        separate = false
        snapshot?.cancel()
        readerImage = nil
        if restoreReader { page?.orderFrontRegardless() }
        if restoreNote && canvas != nil { show() }
    }

    private(set) var pageID = UUID()
    var canvasVisible: Bool { note?.isVisible == true }

    func present(_ value: LiveCanvas, appending: Bool = false) {
        if !appending { pageID = UUID() }
        canvas = value
        if separate { restoreNote = true }
        else if !backgrounded { show(fitContent: true) }
    }

    func show() { show(fitContent: false) }

    private func show(fitContent: Bool) {
        if separate { restoreNote = true; return }
        backgrounded = false
        let panel: NSPanel
        let isNew = note == nil
        if let note {
            panel = note
        } else {
            let window = CanvasPanel(contentRect: .init(x: 0, y: 0, width: 368, height: 456),
                                     styleMask: [.borderless, .nonactivatingPanel, .resizable],
                                     backing: .buffered, defer: false)
            window.dismiss = { [weak self] in self?.hide() }
            panel = window
            panel.backgroundColor = .clear
            panel.isOpaque = false
            panel.level = .floating
            panel.hasShadow = false
            panel.isMovableByWindowBackground = false
            panel.contentMinSize = NSSize(width: 320, height: 210)
            panel.collectionBehavior = [.moveToActiveSpace, .fullScreenAuxiliary]
            panel.hidesOnDeactivate = false
            panel.isReleasedWhenClosed = false
            panel.animationBehavior = .none
            panel.title = "Scubadive Canvas"
            let host = NSHostingView(rootView: NoteSurface(workspace: self))
            host.sizingOptions = []
            panel.contentView = host
            if let area = NSScreen.screens.first?.visibleFrame {
                panel.setFrameTopLeftPoint(.init(x: area.minX + 28, y: area.maxY - 78))
            }
            note = panel
        }
        let wasHidden = !panel.isVisible
        let content = canvas
        let lines = (content?.text.utf8.count ?? 0) / 38 + (content?.items.count ?? 0)
        let drawing = content?.drawing.isEmpty == false
        let fit = restoreFrame == nil && (fitContent || isNew)
        let targetWidth = fit ? max(panel.frame.width, drawing ? 520 : 368) : panel.frame.width
        var height = CGFloat(152 + min(lines, 12) * 41) + (drawing ? targetWidth * 64 / 104 : 0)
        if content == nil { height = 380 }
        height = fit ? min(780, max(222, height)) : panel.frame.height
        let top = panel.frame.maxY
        var target = NSRect(x: panel.frame.minX, y: top - height, width: targetWidth, height: height)
        if let area = panel.screen?.visibleFrame ?? NSScreen.main?.visibleFrame {
            target.size.width = min(targetWidth, area.width)
            target.size.height = min(height, area.height)
            target.origin.y = max(area.minY, min(top, area.maxY) - target.height)
            target.origin.x = min(max(target.minX, area.minX), area.maxX - target.width)
        }
        panel.setFrame(target, display: true)
        guard wasHidden else { return }
        let animate = !NSWorkspace.shared.accessibilityDisplayShouldReduceMotion
        if animate {
            panel.alphaValue = 0
            panel.setFrame(target.offsetBy(dx: 0, dy: -10), display: false)
        }
        panel.orderFrontRegardless()
        if animate {
            NSAnimationContext.runAnimationGroup { context in
                context.duration = 0.26
                context.timingFunction = CAMediaTimingFunction(name: .easeOut)
                panel.animator().setFrame(target, display: true)
                panel.animator().alphaValue = 1
            }
        }
    }

    func hide() {
        restoreNote = false
        backgrounded = true
        note?.orderOut(nil)
    }

    func toggleSize() {
        guard let note, let area = note.screen?.visibleFrame ?? NSScreen.main?.visibleFrame else { return }
        let target: NSRect
        if var previous = restoreFrame {
            previous.size.width = min(previous.width, area.width)
            previous.size.height = min(previous.height, area.height)
            previous.origin.x = max(area.minX, min(previous.minX, area.maxX - previous.width))
            previous.origin.y = max(area.minY, min(previous.minY, area.maxY - previous.height))
            target = previous
            restoreFrame = nil
        } else {
            restoreFrame = note.frame
            // Fit the whole drawing below the controls, even on an ultrawide display.
            let bounds = area.insetBy(dx: 14, dy: 14)
            let width = min(bounds.width, max(note.contentMinSize.width, (bounds.height - 145) * 104 / 64 + 26))
            target = NSRect(x: bounds.midX - width / 2, y: bounds.minY, width: width, height: bounds.height)
        }
        note.setFrame(target, display: true, animate: !NSWorkspace.shared.accessibilityDisplayShouldReduceMotion)
    }

    func exportDrawing(title: String, svg: String) {
        guard let note, note.attachedSheet == nil else { return }
        let save = NSSavePanel()
        save.allowedContentTypes = [.svg]
        let name = String(title.prefix(48)).components(separatedBy: CharacterSet(charactersIn: "/:").union(.newlines)).joined(separator: "-")
        save.nameFieldStringValue = (name.isEmpty ? "Drawing" : name) + ".svg"
        save.beginSheetModal(for: note) { [weak note] response in
            guard response == .OK, let url = save.url else { return }
            do { try svg.write(to: url, atomically: true, encoding: .utf8) }
            catch {
                if let note { NSAlert(error: error).beginSheetModal(for: note, completionHandler: nil) }
            }
        }
    }

    func clear() {
        canvas = nil
        restoreFrame = nil
        if let note, let sheet = note.attachedSheet { note.endSheet(sheet, returnCode: .cancel) }
        note?.orderOut(nil)
        note?.contentView = nil
        note = nil
        backgrounded = false
    }

    func browse() -> LiveBrowser {
        if separate { restoreReader = true }
        if let browser { return browser }
        let next = LiveBrowser()
        let panel = NSPanel(contentRect: .init(x: 0, y: 0, width: 720, height: 560),
                            styleMask: [.titled, .closable, .resizable, .nonactivatingPanel],
                            backing: .buffered, defer: false)
        panel.title = "Scubadive • Private workspace"
        panel.isReleasedWhenClosed = false
        panel.hidesOnDeactivate = false
        panel.sharingType = .none
        panel.contentMinSize = NSSize(width: 460, height: 320)
        let host = NSHostingView(rootView: LiveBrowserView(browser: next))
        host.sizingOptions = []
        panel.contentView = host
        panel.center()
        host.layoutSubtreeIfNeeded()
        if !separate { panel.orderFrontRegardless() }
        page = panel
        browser = next
        return next
    }

    func showBrowser() { if !separate { browse().web.window?.orderFrontRegardless() } }

    func endCall() {
        separate = false
        snapshot?.cancel()
        snapshot = nil
        readerImage = nil
        browser?.web.stopLoading()
        page?.orderOut(nil)
        page?.contentView = nil
        page = nil
        browser = nil
        backgrounded = false
    }
}

private struct NoteSurface: View {
    @ObservedObject var workspace: LiveWorkspace
    var body: some View {
        let blank = LiveCanvas(title: "Canvas", text: "", style: .numbered, items: [], drawing: [])
        LiveCanvasView(canvas: workspace.canvas ?? blank, close: workspace.hide, clear: workspace.clear,
                       expanded: workspace.restoreFrame != nil, resize: workspace.toggleSize,
                       export: workspace.exportDrawing)
            .id(workspace.pageID)
            .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .top)
    }
}
