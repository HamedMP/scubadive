import AppKit
import SwiftUI

private final class CanvasPanel: NSPanel {
    override var canBecomeKey: Bool { true }
}

/// The note and the browser belong to Scubadive. Presenting either must not
/// activate another application or send keyboard events to the foreground.
@MainActor final class LiveWorkspace: NSObject, ObservableObject {
    static let shared = LiveWorkspace()
    @Published private(set) var canvas: LiveCanvas?
    private var note: NSPanel?
    private var page: NSPanel?
    private var browser: LiveBrowser?
    private var backgrounded = false

    func present(_ value: LiveCanvas) {
        canvas = value
        if !backgrounded { show() }
    }

    func show() {
        backgrounded = false
        let panel: NSPanel
        if let note {
            panel = note
        } else {
            panel = CanvasPanel(contentRect: .init(x: 0, y: 0, width: 368, height: 456),
                            styleMask: [.borderless, .nonactivatingPanel, .resizable],
                            backing: .buffered, defer: false)
            panel.backgroundColor = .clear
            panel.isOpaque = false
            panel.level = .floating
            panel.hasShadow = false
            panel.isMovableByWindowBackground = false
            panel.contentMinSize = NSSize(width: 320, height: 210)
            panel.collectionBehavior = [.moveToActiveSpace, .fullScreenAuxiliary]
            panel.hidesOnDeactivate = false
            panel.isReleasedWhenClosed = false
            panel.sharingType = .none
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
        let targetWidth = max(panel.frame.width, drawing ? 520 : 368)
        var height = CGFloat(152 + min(lines, 12) * 41 + (drawing ? 310 : 0))
        if content == nil { height = 380 }
        height = min(680, max(222, height))
        let top = panel.frame.maxY
        var target = NSRect(x: panel.frame.minX, y: top - height, width: targetWidth, height: height)
        if let area = panel.screen?.visibleFrame {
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
        backgrounded = true
        note?.orderOut(nil)
    }

    func clear() {
        canvas = nil
        note?.orderOut(nil)
        note?.contentView = nil
        note = nil
        backgrounded = false
    }

    func browse() -> LiveBrowser {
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
        panel.orderFrontRegardless()
        page = panel
        browser = next
        return next
    }

    func showBrowser() { browse().web.window?.orderFrontRegardless() }

    func endCall() {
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
        LiveCanvasView(canvas: workspace.canvas ?? blank, hide: workspace.hide, close: workspace.clear)
            .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .top)
    }
}
