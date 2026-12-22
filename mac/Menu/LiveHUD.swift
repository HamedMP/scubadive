import AppKit
import Combine
import SwiftUI

private final class BadgePanel: NSPanel {
    var atScreenEdge = false
    override func constrainFrameRect(_ frameRect: NSRect, to screen: NSScreen?) -> NSRect {
        atScreenEdge ? frameRect : super.constrainFrameRect(frameRect, to: screen)
    }
    var typing = false
    override var canBecomeKey: Bool { typing }
    override var canBecomeMain: Bool { false }
}

private final class BadgeHost<Content: View>: NSHostingView<Content> {
    override func acceptsFirstMouse(for event: NSEvent?) -> Bool { true }
}

@MainActor final class LiveHUD: NSObject, NSWindowDelegate, ObservableObject {
    static let shared = LiveHUD()
    private var launcherEnabled = false
    private var placement = LivePlacement.notch
    private var idleBubble: BadgePanel?
    private var notch: BadgePanel?
    private let notchState = NotchState()
    private var layout: NotchLayout?
    private var hoverTimer: Timer?
    private var changedAt: TimeInterval?
    private var activeDisplay: CGDirectDisplayID?
    private var candidate: (display: CGDirectDisplayID, since: TimeInterval)?
    @Published var menuVisible = false
    private var lastPointerPosition: CGPoint?
    private var lastFocusedDisplay: CGDirectDisplayID?
    private var bubble: BadgePanel?
    private var controls: BadgePanel?
    private var lastControlHover: TimeInterval?
    private var captureInProgress = false
    private var captionObserver: AnyCancellable?
    private var captionAnchor: (area: CGRect, size: CGSize, rect: CGRect)?
    private var lastCaptionUpdate = Date.distantPast
    private var modeObserver: AnyCancellable?
    private var layoutObserver: AnyCancellable?
    private var approval: BadgePanel?
    private var captions: BadgePanel?
    private var reviewObserver: AnyCancellable?
    private var screenObserver: AnyCancellable?
    private var screenPanel: BadgePanel?
    private var pinned = false
    private var peeking = false

    func previewTask(_ open: Bool) {
        pinned = open
        peeking = false
        changedAt = nil
        position()
    }

    private func trackTask(_ layout: NotchLayout) {
        guard !pinned, approval == nil, controls?.isKeyWindow != true else { return }
        let point = NSEvent.mouseLocation
        let inside = layout.contains(point, expanded: false) ||
            (peeking && screenPanel?.frame.insetBy(dx: -8, dy: -12).contains(point) == true) ||
            (peeking && controls?.isVisible == true && controls?.frame.contains(point) == true)
        guard inside != peeking else { changedAt = nil; return }
        let now = ProcessInfo.processInfo.systemUptime
        if changedAt == nil { changedAt = now }
        if now - (changedAt ?? now) >= (inside ? 0.075 : 0.32) {
            peeking = inside
            changedAt = nil
            position()
        }
    }

    private override init() {
        super.init()
        NotificationCenter.default.addObserver(self, selector: #selector(position),
            name: NSApplication.didChangeScreenParametersNotification, object: nil)
        NSWorkspace.shared.notificationCenter.addObserver(self, selector: #selector(position),
            name: NSWorkspace.activeSpaceDidChangeNotification, object: nil)
    }

    private func panel<V: View>(_ view: V, width: CGFloat, height: CGFloat) -> BadgePanel {
        let panel = BadgePanel(contentRect: NSRect(x: 0, y: 0, width: width, height: height),
                               styleMask: [.borderless, .nonactivatingPanel], backing: .buffered, defer: false)
        panel.level = .statusBar
        panel.collectionBehavior = [.canJoinAllSpaces, .fullScreenAuxiliary, .stationary, .ignoresCycle]
        panel.isOpaque = false
        panel.backgroundColor = .clear
        panel.hasShadow = false
        panel.hidesOnDeactivate = false
        panel.animationBehavior = .none
        panel.isReleasedWhenClosed = false
        let host = BadgeHost(rootView: view)
        host.sizingOptions = []
        panel.contentView = host
        return panel
    }

    // Pointer tracking runs independently of the notch so displays can be
    // added and removed even when the laptop lid is closed.
    func resume() {
        launcherEnabled = true
        changePlacement(UserDefaults.standard.string(forKey: LivePlacement.key).flatMap(LivePlacement.init(rawValue:)) ?? .notch)
    }

    func changePlacement(_ next: LivePlacement) {
        placement = next
        activeDisplay = nil
        lastPointerPosition = nil
        lastFocusedDisplay = nil
        notchState.menuOpen = false
        guard launcherEnabled else { return }
        candidate = nil
        clearIdleBubble()
        if next == .menuBar {
            hoverTimer?.invalidate()
            hoverTimer = nil
            releaseComposer()
        } else if hoverTimer == nil {
            let timer = Timer(timeInterval: 0.05, target: self, selector: #selector(trackPointer), userInfo: nil, repeats: true)
            timer.tolerance = 0.008
            RunLoop.main.add(timer, forMode: .common)
            hoverTimer = timer
        }
        position()
    }

    func suspend() {
        launcherEnabled = false
        hoverTimer?.invalidate()
        hoverTimer = nil
        activeDisplay = nil
        candidate = nil
        clearIdleBubble()
        clearNotch()
        menuVisible = false
    }

    fileprivate func startFromNotch() {
        guard launcherEnabled, LiveSession.shared.phase == .idle,
              LiveShortcuts.shared.desktopActive else { return }
        candidate = nil
        let home = ScubadiveHome.shared
        if home.access.ready { home.startLive() }
        else { home.show(.settings) }
    }

    func show() {
        let live = LiveSession.shared
        if controls == nil {
            candidate = nil
            clearIdleBubble()
            notchState.menuOpen = false
            if live.fromPhone {
                bubble = panel(LiveBubble(live: live), width: 82, height: 58)
                controls = panel(LiveControls(live: live), width: controlWidth(sharing: live.allowDesktop), height: 40)
            } else {
                bubble = panel(ModeBubble(live: live), width: 80, height: 72)
                controls = panel(FloatingComposer(live: live), width: FloatingComposer.panelWidth, height: 44)
                controls?.typing = live.textMode
                // The fallback audio hint only becomes visible once connected.
                layoutObserver = live.$readMode.combineLatest(live.$phase, live.$compactHandoff).dropFirst().receive(on: RunLoop.main)
                    .sink { [weak self] _ in self?.position() }
                modeObserver = live.$textMode.removeDuplicates().dropFirst().receive(on: RunLoop.main)
                    .sink { [weak self] text in
                        guard let self, let bar = self.controls else { return }
                        self.releaseComposer()
                        bar.typing = text
                        self.position()
                        if text, live.canSubmitText, !live.offscreen {
                            bar.makeKeyAndOrderFront(nil)
                            self.bubble?.orderFrontRegardless()
                        }
                    }
            }
            screenObserver = live.$taskScreen.removeDuplicates().dropFirst().receive(on: RunLoop.main)
                .sink { [weak self] _ in
                    guard let self else { return }
                    if live.offscreen { self.releaseComposer() }
                    self.notchState.expanded = false
                    self.previewTask(false)
                }
            captions = panel(LiveCaptions(live: live), width: 440, height: live.textMode || live.writtenReplies ? 266 : 122)
            captions?.ignoresMouseEvents = true
            // Re-evaluate once per utterance. Keep the bubble and a streaming
            // answer stable even while the screen changes behind them.
            captionObserver = live.$heard.merge(with: live.$spoken).dropFirst(2)
                .receive(on: RunLoop.main).sink { [weak self] text in
                    guard let self, !text.isEmpty else { return }
                    let now = Date()
                    defer { self.lastCaptionUpdate = now }
                    guard now.timeIntervalSince(self.lastCaptionUpdate) > 1.4 else { return }
                    self.captionAnchor = nil
                    self.position()
                }
            reviewObserver = live.$review.sink { [weak self] review in
                guard let self else { return }
                self.remove(self.approval)
                self.approval = nil
                if let review {
                    self.notchState.menuOpen = false
                    self.releaseComposer()
                    let visible = self.callScreen(NSScreen.screens)?.visibleFrame.size
                        ?? NSSize(width: 720, height: 720)
                    let card = LiveReview(request: review)
                    let size = card.size(in: visible)
                    self.approval = self.panel(card, width: size.width, height: size.height)
                    // Approval details and frozen previews are private even
                    // when the user takes a screenshot of the regular HUD.
                    self.approval?.sharingType = .none
                    if let notch = self.notch, !live.offscreen {
                        self.notchState.expanded = true
                        notch.ignoresMouseEvents = NSEvent.mouseLocation.y >= (self.layout?.top ?? 0) - (self.layout?.height ?? 0)
                    }
                }
                self.position()
                self.approval?.orderFrontRegardless()
            }
        }
        position()
    }

    // Leave the composer in view but return keyboard focus to the target app
    // before Live validates the foreground window and requests desktop input.
    fileprivate func releaseComposer() {
        guard let controls, controls.isKeyWindow else { return }
        controls.makeFirstResponder(nil)
        controls.orderOut(nil)
        controls.orderFrontRegardless()
        bubble?.orderFrontRegardless()
    }

    fileprivate func focusComposer() {
        guard let bar = controls, bar.typing, LiveSession.shared.review == nil else { return }
        bar.makeKeyAndOrderFront(nil)
        bubble?.orderFrontRegardless()
    }

    // Capture only the two local AppKit surfaces. Never open a screen picker,
    // copy a text draft, or include an approval, caption or desktop window.
    func captureControls() async throws -> NSImage? {
        let live = LiveSession.shared
        guard launcherEnabled, !captureInProgress, live.phase == .talking, !live.fromPhone,
              !live.offscreen, live.review == nil, !live.compactHandoff,
              let bubble, bubble.isVisible, let bar = controls else { return nil }
        captureInProgress = true
        // A text field may hold a private draft. Reveal the voice controls on
        // a separate non-key surface without switching the microphone mode.
        let alternate = live.textMode || live.muted || live.status == "Your turn" || live.status == "Playing 2048"
        let target = alternate ? panel(FloatingComposer(live: live, captureVoice: true),
                                       width: FloatingComposer.panelWidth, height: 44) : bar
        defer {
            if alternate { remove(target) }
            captureInProgress = false
            position()
        }
        if alternate {
            target.ignoresMouseEvents = true
            target.setFrameTopLeftPoint(.init(x: bubble.frame.midX - target.frame.width / 2, y: bar.frame.maxY))
        }
        target.orderFrontRegardless()
        // Let SwiftUI finish its entrance animation and commit the visible views.
        try await Task.sleep(for: .milliseconds(360))
        guard self.bubble === bubble, controls === bar, bubble.isVisible, target.isVisible,
              live.phase == .talking, live.review == nil, !live.offscreen, !live.compactHandoff,
              alternate || (!live.textMode && !live.muted), bubble.screen == target.screen else { return nil }
        let bounds = bubble.frame.union(target.frame).insetBy(dx: -6, dy: -6)
        let image = NSImage(size: bounds.size)
        image.lockFocus()
        defer { image.unlockFocus() }
        for window in [bubble, target] {
            guard let view = window.contentView else { return nil }
            view.layoutSubtreeIfNeeded()
            guard let bitmap = view.bitmapImageRepForCachingDisplay(in: view.bounds) else { return nil }
            view.cacheDisplay(in: view.bounds, to: bitmap)
            guard bitmap.draw(in: window.frame.offsetBy(dx: -bounds.minX, dy: -bounds.minY)) else { return nil }
        }
        return image
    }

    static func copyControls(_ image: NSImage, to board: NSPasteboard) -> Bool {
        guard let tiff = image.tiffRepresentation, let rep = NSBitmapImageRep(data: tiff),
              let png = rep.representation(using: .png, properties: [:]) else { return false }
        let item = NSPasteboardItem()
        guard item.setData(png, forType: .png), item.setData(tiff, forType: .tiff) else { return false }
        board.clearContents()
        return board.writeObjects([item])
    }

    private func remove(_ panel: BadgePanel?) {
        panel?.delegate = nil
        panel?.orderOut(nil)
        panel?.contentView = nil
        panel?.close()
    }

    func hide() {
        notchState.menuOpen = false
        lastControlHover = nil
        captionObserver = nil
        captionAnchor = nil
        lastCaptionUpdate = .distantPast
        modeObserver = nil
        layoutObserver = nil
        reviewObserver = nil
        screenObserver = nil
        pinned = false
        peeking = false
        remove(screenPanel)
        screenPanel = nil
        for panel in [controls, captions, bubble, approval] { remove(panel) }
        controls = nil
        captions = nil
        bubble = nil
        approval = nil
        candidate = nil
        // Collapse after Stop so a second click cannot hit Start Live.
        if notchState.expanded {
            notchState.expanded = false
            notch?.ignoresMouseEvents = true
            changedAt = nil
        }
        position()
    }

    private func clearNotch() {
        notchState.menuOpen = false
        changedAt = nil
        remove(notch)
        notch = nil
        layout = nil
        notchState.expanded = false
    }

    private func clearIdleBubble() {
        remove(idleBubble)
        idleBubble = nil
    }

    private func displayID(_ screen: NSScreen) -> CGDirectDisplayID? {
        (screen.deviceDescription[NSDeviceDescriptionKey("NSScreenNumber")] as? NSNumber)?.uint32Value
    }

    private func pointerScreen(_ screens: [NSScreen]) -> NSScreen? {
        guard let index = NotchLayout.screenIndex(at: NSEvent.mouseLocation, in: screens.map(\.frame))
        else { return nil }
        return screens[index]
    }

    private func callScreen(_ screens: [NSScreen]) -> NSScreen? {
        if let activeDisplay, let screen = screens.first(where: { displayID($0) == activeDisplay }) {
            return screen
        }
        return pointerScreen(screens) ?? screens.first
    }

    private func notchLayout(_ screen: NSScreen) -> NotchLayout? {
        NotchLayout(screen: screen.frame, inset: screen.safeAreaInsets.top,
                    left: screen.auxiliaryTopLeftArea, right: screen.auxiliaryTopRightArea)
    }

    private func followPointer() {
        guard placement != .menuBar, !notchState.menuOpen, controls?.isKeyWindow != true, approval == nil,
              NSEvent.pressedMouseButtons == 0 else { candidate = nil; return }
        let screens = NSScreen.screens
        guard screens.count > 1, let screen = pointerScreen(screens), let pointer = displayID(screen)
        else { candidate = nil; return }
        let focus = NSScreen.main.flatMap(displayID)
        // Follow a keyboard-driven display switch until the pointer moves again.
        // Prefer a crossing over a focus change, and ignore brief crossings.
        let now = ProcessInfo.processInfo.systemUptime
        let point = NSEvent.mouseLocation
        if lastPointerPosition != point {
            if candidate?.display != pointer { candidate = (pointer, now) }
        } else if let focus, focus != lastFocusedDisplay {
            candidate = (focus, now)
        }
        lastPointerPosition = point
        lastFocusedDisplay = focus
        guard let next = candidate else { return }
        guard next.display != activeDisplay else { candidate = nil; return }
        guard now - next.since >= 0.20 else { return }
        candidate = nil
        activeDisplay = next.display
        position()
    }

    // Mouse events don't reach the camera cutout. Read the pointer position
    // without monitoring clicks, keys or other applications' events.
    @objc private func trackPointer() {
        followPointer()
        if let bubble, bubble.isVisible, let bar = controls {
            updateControls(bar, bubble: bubble, at: NSEvent.mouseLocation, now: ProcessInfo.processInfo.systemUptime)
        }
        guard let layout, let notch else { return }
        if LiveSession.shared.offscreen { trackTask(layout); return }
        let expanded = notchState.expanded
        let pointer = NSEvent.mouseLocation
        let inside = layout.contains(pointer, expanded: expanded)
        // The extra transparent panel area above the controls must not
        // intercept clicks in the menu bar, including while expanded.
        let interactive = expanded && pointer.y < layout.top - layout.height
        if notch.ignoresMouseEvents == interactive { notch.ignoresMouseEvents = !interactive }
        let wanted = inside || notchState.menuOpen || approval != nil || NSWorkspace.shared.isVoiceOverEnabled
        if wanted == expanded { changedAt = nil; return }
        let now = ProcessInfo.processInfo.systemUptime
        if changedAt == nil { changedAt = now }
        guard now - (changedAt ?? now) >= (wanted ? 0.045 : 0.22) else { return }
        changedAt = nil
        notch.ignoresMouseEvents = !wanted || pointer.y >= layout.top - layout.height
        notchState.expanded = wanted
        if wanted && inside { LiveSession.shared.prepareScreenCall() }
        if wanted && inside && approval == nil &&
            !NSWorkspace.shared.isVoiceOverEnabled &&
            (UserDefaults.standard.object(forKey: "live.notch.haptics") as? Bool ?? true) {
            NSHapticFeedbackManager.defaultPerformer.perform(.alignment, performanceTime: .now)
        }
        position()
    }

    private func updateControls(_ bar: BadgePanel, bubble: BadgePanel, at point: CGPoint, now: TimeInterval) {
        let live = LiveSession.shared
        let persistent = live.phase != .talking || live.fromPhone || live.compactHandoff ||
            live.review != nil || live.offscreen || placement == .menuBar || NSWorkspace.shared.isVoiceOverEnabled
        // The animated drop is 56 points across, a little above panel center.
        // Include its border and the path down to the bar, but never let an
        // invisible bar intercept clicks or reveal itself under the pointer.
        let overDrop = hypot(point.x - bubble.frame.midX, point.y - bubble.frame.midY - 5) <= 33
        let overBar = bar.isVisible && bar.frame.insetBy(dx: -3, dy: -7).contains(point)
        if overDrop || overBar { lastControlHover = now }
        let linger = lastControlHover.map { now - $0 < 0.24 } ?? false
        let visible = persistent || bar.isKeyWindow || captureInProgress || linger
        if visible != bar.isVisible {
            if visible { bar.orderFrontRegardless() } else { bar.orderOut(nil) }
        }
    }

    private func updateNotch(on screen: NSScreen) {
        let next = placement == .notch && (controls == nil || LiveSession.shared.fromPhone || LiveSession.shared.offscreen) ? notchLayout(screen) : nil
        guard next != layout else { return }
        clearNotch()
        guard let next else { return }
        layout = next
        controls?.orderOut(nil)
        bubble?.orderOut(nil)
        let view = NotchView(layout: next, state: notchState, live: LiveSession.shared)
        let frame = next.frame(expanded: true)
        let island = panel(view, width: frame.width, height: frame.height)
        island.atScreenEdge = true
        island.delegate = self
        island.level = NSWindow.Level(rawValue: NSWindow.Level.statusBar.rawValue + 1)
        island.ignoresMouseEvents = true
        island.contentView?.wantsLayer = true
        island.setFrame(frame, display: true)
        island.orderFrontRegardless()
        notch = island
    }

    @objc func position() {
        guard launcherEnabled else { return }
        let screens = NSScreen.screens
        guard let screen = callScreen(screens) else {
            clearNotch()
            clearIdleBubble()
            return
        }
        activeDisplay = displayID(screen)
        let surfaces = placement.idleControls(hasNotch: notchLayout(screen) != nil)
        if menuVisible != surfaces.menu { menuVisible = surfaces.menu }
        if !surfaces.bubble || controls != nil { clearIdleBubble() }
        updateNotch(on: screen)
        let top = min(screen.visibleFrame.maxY, screen.frame.maxY - screen.safeAreaInsets.top)
        func place(_ panel: BadgePanel?, _ y: CGFloat) {
            guard let panel else { return }
            panel.setFrameTopLeftPoint(NSPoint(x: round((layout?.center ?? screen.frame.midX) - panel.frame.width / 2), y: y))
        }
        let textMode = LiveSession.shared.textMode && !LiveSession.shared.fromPhone
        let reading = LiveSession.shared.writtenReplies
        let live = LiveSession.shared
        if live.taskScreen != .here && controls != nil && screenPanel == nil {
            screenPanel = panel(TaskScreenView(live: live), width: 580, height: 48)
            screenPanel?.sharingType = .none
        }
        if live.taskScreen == .here || approval != nil { screenPanel?.orderOut(nil) }
        if live.offscreen && controls != nil {
            bubble?.orderOut(nil)
            captions?.orderOut(nil)
            if let approval {
                controls?.orderOut(nil)
                place(approval, top - 8)
                return
            }
            let expanded = pinned || (peeking && layout != nil) || NSWorkspace.shared.isVoiceOverEnabled
            let showBar = expanded && textMode
            let available = screen.visibleFrame.height - (showBar ? 120 : 20)
            let height = expanded ? min(388, max(180, available)) : 42
            if expanded || layout == nil {
                let width = min(expanded ? 620 : 214, screen.visibleFrame.width - 12)
                screenPanel?.setContentSize(.init(width: width, height: height))
                place(screenPanel, top - 8)
                if screenPanel?.isVisible == false { screenPanel?.orderFrontRegardless() }
            } else { screenPanel?.orderOut(nil) }
            if showBar, let controls {
                controls.setContentSize(live.compactHandoff ? FloatingComposer.compactSize : NSSize(width: 440, height: 98))
                place(controls, top - height - 14)
                if !controls.isVisible { controls.orderFrontRegardless() }
            } else { controls?.orderOut(nil) }
            return
        }
        let menuOnly = placement == .menuBar && !textMode
        if menuOnly {
            if live.taskScreen == .offer, approval == nil, let screenPanel, !reading {
                screenPanel.setContentSize(.init(width: min(610, screen.visibleFrame.width - 12), height: 48))
                place(screenPanel, top - 8)
                screenPanel.orderFrontRegardless()
            }
            for panel in [bubble, controls] { panel?.orderOut(nil) }
            if !reading {
                captions?.orderOut(nil)
                place(approval, top - 12)
                return
            }
        }
        if surfaces.bubble && controls == nil {
            if idleBubble == nil {
                idleBubble = panel(IdleBubble(state: notchState), width: 60, height: 58)
            }
            place(idleBubble, top - 8)
            idleBubble?.orderFrontRegardless()
            return
        }
        let bottom: CGFloat
        if menuOnly {
            bottom = top - 6
        } else if let layout, let notch {
            // The window stays still. Animate the mask inside it so the text,
            // camera gap and controls never get resized by the window server.
            let frame = layout.frame(expanded: true)
            if notch.frame != frame { notch.setFrame(frame, display: true) }
            bottom = layout.frame(expanded: notchState.expanded).minY
        } else {
            guard let bar = controls else { return }
            let phone = LiveSession.shared.fromPhone
            let compact = !phone && LiveSession.shared.compactHandoff
            if compact {
                bubble?.orderOut(nil)
                let size = FloatingComposer.compactSize
                if bar.frame.size != size { bar.setContentSize(size) }
            } else if !phone {
                let voiceHeight: CGFloat = LiveSession.shared.standardAudio ? 84 : 44
                let size = NSSize(width: textMode ? 440 : FloatingComposer.panelWidth, height: textMode ? 98 : voiceHeight)
                if bar.frame.size != size { bar.setContentSize(size) }
            }
            place(bubble, top - (phone ? 0 : 4))
            let barTop = top - (compact ? 6 : phone ? 70 : 4 + FloatingComposer.voiceOffset)
            place(bar, barTop)
            if let bubble, !compact {
                updateControls(bar, bubble: bubble, at: NSEvent.mouseLocation, now: ProcessInfo.processInfo.systemUptime)
                if !bubble.isVisible { bubble.orderFrontRegardless() }
            } else if !bar.isVisible { bar.orderFrontRegardless() }
            bottom = barTop - bar.frame.height
        }
        place(approval, bottom - 6)
        var captionTop = bottom - (approval.map { $0.frame.height + 6 } ?? 0)
        if live.taskScreen == .offer, approval == nil, let screenPanel {
            screenPanel.setContentSize(.init(width: min(610, screen.visibleFrame.width - 12), height: 48))
            place(screenPanel, bottom - 6)
            screenPanel.orderFrontRegardless()
            captionTop -= 54
        }
        if let captions {
            let style = live.captionStyle
            let area = screen.visibleFrame
            let scale = max(1, CGFloat(style.size) / 17)
            let width = min(area.width, 440 * scale)
            let height = min(captionTop - area.minY, (textMode || reading ? 266 : 136) * scale)
            if height >= 60 {
                let x = area.minX + (area.width - width) * CGFloat(style.x) / 100
                let y = captionTop - height - (captionTop - height - area.minY) * CGFloat(style.y) / 100
                var rect = NSRect(x: x.rounded(), y: y.rounded(), width: width, height: height)
                if style.automatic, live.phase == .talking, !live.fromPhone, !live.compactHandoff,
                   !live.spoken.isEmpty || !live.heard.isEmpty {
                    let usable = CGRect(x: area.minX, y: area.minY, width: area.width, height: captionTop - area.minY)
                    if let anchor = captionAnchor, anchor.area == usable, anchor.size == rect.size {
                        rect = anchor.rect
                    } else {
                        let map = displayID(screen).flatMap { live.captionSpace(on: $0) }
                        let windows = map == nil ? CaptionSpace.windows(primaryTop: screens.first?.frame.maxY ?? 0) : []
                        rect = CaptionSpace.choose(preferred: rect, area: usable, screen: screen.frame,
                                                   pointer: NSEvent.mouseLocation, grid: map, windows: windows)
                        captionAnchor = (usable, rect.size, rect)
                    }
                }
                if captions.frame != rect { captions.setFrame(rect, display: true) }
                if !captions.isVisible { captions.orderFrontRegardless() }
            } else {
                captions.orderOut(nil)
            }
        }
    }
}

private func controlWidth(sharing: Bool) -> CGFloat { sharing ? 436 : 278 }

// Deterministic 440 × 186 pt composition for offline rendering. Runtime panels
// reuse the two views separately so only the small control area takes clicks.
struct LiveBadge: View {
    let muted: Bool
    let status: String
    let heard: String
    let spoken: String
    var phase: Double = 0.35
    var allowDesktop: Bool = false
    var pop: Double = 1
    var onMute: () -> Void = {}
    var onStop: () -> Void = {}

    var body: some View {
        VStack(spacing: 0) {
            BadgeBubble(muted: muted, phase: phase, pop: pop, speaking: false, onMute: onMute)
                .frame(height: 48).offset(y: 5).zIndex(1)
            BadgeControls(muted: muted, status: status, allowDesktop: allowDesktop,
                          onMute: onMute, onStop: onStop, onType: {})
            BadgeCaption(text: spoken.isEmpty ? heard : spoken, user: spoken.isEmpty)
        }
        .frame(width: 440, height: 186, alignment: .top)
    }
}

private struct LiveBubble: View {
    @ObservedObject var live: LiveSession
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @State private var appeared = Date.now
    @State private var lastSpeech = Date.distantPast

    var body: some View {
        TimelineView(.animation(minimumInterval: 1.0 / 24, paused: reduceMotion || (live.muted && !live.working))) { time in
            let still = reduceMotion || (live.muted && !live.working)
            let phase = still ? 0.35 : time.date.timeIntervalSinceReferenceDate / 3.2
            let pop = still ? 1 : min(1, max(0, time.date.timeIntervalSince(appeared) / 0.44))
            let speaking = !still && (live.working || time.date.timeIntervalSince(lastSpeech) < 0.7)
            BadgeBubble(muted: live.muted, phase: phase, pop: pop, speaking: speaking,
                        onMute: { live.toggleMute() })
        }
        .onChange(of: live.spoken) { _, _ in lastSpeech = .now }
        .onChange(of: live.heard) { _, _ in lastSpeech = .now }
    }
}

private struct LiveControls: View {
    @ObservedObject var live: LiveSession

    var body: some View {
        BadgeControls(muted: live.muted, status: live.status, allowDesktop: live.allowDesktop,
                      connecting: live.phase != .talking, busy: live.working || live.status == "Your turn",
                      quietReplies: live.quietReplies, onSpeaker: { live.quietReplies.toggle() },
                      onMute: { live.toggleMute() }, onStop: { live.stop() },
                      onType: {})
    }
}

private struct ModeBubble: View {
    @ObservedObject var live: LiveSession
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @State private var entered = false

    var body: some View {
        Button {
            LiveHUD.shared.releaseComposer()
            live.setTextMode(!live.textMode)
        } label: {
            FloatingDrop(active: live.working || live.phase == .connecting, muted: live.muted && !live.textMode)
                .frame(width: 56, height: 56)
                .contentShape(RoundedRectangle(cornerRadius: 12, style: .continuous))
                .offset(y: -5)
                .frame(width: 80, height: 72)
                .opacity(live.muted && !live.textMode ? 0.6 : 1)
                .scaleEffect(entered || reduceMotion ? 1 : 0.72)
                .offset(y: entered || reduceMotion ? 0 : -14)
        }
        .buttonStyle(.plain)
        .disabled(live.phase != .talking || live.changingMic || live.review != nil)
        .accessibilityLabel(live.textMode ? "Switch to voice" : "Switch to silent text")
        .help(live.textMode ? "Switch to voice" : "Switch to silent text")
        .onAppear { entered = true }
        .animation(reduceMotion ? nil : .spring(duration: 0.34, bounce: 0.12), value: entered)
    }
}

private struct FloatingComposer: View {
    static let panelWidth: CGFloat = 282
    static let compactSize = NSSize(width: 178, height: 36)
    // Keep the control bar clear of the moving drop and its shadow.
    static let voiceOffset: CGFloat = 68
    @ObservedObject var live: LiveSession
    var captureVoice = false
    @State private var draft = ""
    @FocusState private var focused: Bool
    @State private var appeared = false
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    private var canSend: Bool { live.canSubmitText && LiveProtocol.typed(draft) != nil }

    private func send() {
        guard canSend else { return }
        focused = false
        LiveHUD.shared.releaseComposer()
        if live.submitText(draft) { draft = "" }
    }

    private var status: String {
        if captureVoice { return "Talk or type" }
        if live.phase != .talking { return "Connecting…" }
        if live.iPhone != nil { return "iPhone" }
        if live.status == "Your turn" || live.status == "Playing 2048" { return live.status }
        return live.muted ? "Muted" : "Talk or type"
    }

    private var voiceInput: some View {
        HStack(spacing: 0) {
            Button { live.toggleMute() } label: {
                Image(systemName: live.muted ? "mic.slash.fill" : "mic.fill")
                    .font(.system(size: 16)).frame(width: 34, height: 36).contentShape(Rectangle())
            }
            .disabled(live.phase != .talking || live.changingMic)
            .accessibilityLabel(live.muted ? "Unmute microphone" : "Mute microphone")
            Button { live.setTextMode(true) } label: {
                Text(status).font(.system(size: 16, weight: .medium))
                    .frame(maxWidth: .infinity, minHeight: 36, alignment: .leading).contentShape(Rectangle())
            }.disabled(live.phase != .talking || live.changingMic || live.review != nil)
            SpeakerControl(quiet: live.quietReplies) { live.quietReplies.toggle() }
        }
    }

    private var textInput: some View {
        HStack(spacing: 6) {
            TextField("Message", text: $draft, prompt: Text(live.phase == .talking ? "Type a message" : status)
                          .foregroundColor(.white.opacity(0.76)))
                .textFieldStyle(.plain).focused($focused)
                .font(.system(size: 17)).padding(.leading, 19)
                .onSubmit(send)
                .onExitCommand { focused = false; LiveHUD.shared.releaseComposer() }
                .disabled(live.phase != .talking || live.review != nil)
            Button(action: send) {
                Image(systemName: "arrow.up.circle.fill")
                    .font(.system(size: 25)).frame(width: 34, height: 34)
                    .foregroundStyle(canSend ? Color.white : Color.white.opacity(0.38))
            }.disabled(!canSend).accessibilityLabel("Send")
        }
    }

    private var details: some View {
        HStack(spacing: 12) {
            if live.textMode {
                TimelineView(.periodic(from: .now, by: 1)) { _ in
                    Text(live.callTime).monospacedDigit()
                }
                if draft.utf8.count > 2048 {
                    Text("Shorten message")
                } else if live.status.contains("to use voice") {
                    Text(live.status)
                } else {
                    Label("Silent", systemImage: "speaker.slash.fill")
                }
                Button("Voice") { live.setTextMode(false) }
                    .disabled(live.changingMic || live.review != nil || live.phase != .talking)
            } else if live.standardAudio {
                Text("Audio only · Try headphones")
            }
        }
        .font(.system(size: 13, weight: .medium)).lineLimit(1).minimumScaleFactor(0.86)
        .padding(.horizontal, 15).frame(height: 32)
        .background(Color.diveInk.opacity(0.82), in: Capsule())
        .overlay(Capsule().strokeBorder(.white.opacity(0.30)))
    }

    private var handoffStatus: String {
        if live.phase == .connecting { return "Starting…" }
        if live.writing { return "Writing…" }
        return "Ask…"
    }

    private var sharingStatus: String {
        if let device = live.iPhone { return device.handsFree ? "iPhone · Hands-free" : "iPhone · Review each action" }
        guard live.phase == .talking else { return "Starting video…" }
        if live.offscreen { return "Mac sharing paused" }
        return live.handsFree ? "Sharing primary screen · Hands-free" : "Sharing primary screen"
    }

    private var screenButton: some View {
        Button {
            if live.offscreen { LiveHUD.shared.previewTask(true) }
            else { live.moveTask() }
        } label: {
            Image(systemName: live.offscreen ? "rectangle.on.rectangle" : "display")
                .frame(width: 22, height: 28).contentShape(Rectangle())
        }
        .disabled(!live.canMoveTask)
        .help(live.offscreen ? sharingStatus : sharingStatus + ". Move to a separate workspace and pause Mac video and input.")
        .accessibilityLabel(live.offscreen ? "Show workspace" : "Move to a separate workspace")
        .accessibilityValue(sharingStatus)
    }

    var body: some View {
        let typing = live.textMode && !captureVoice
        if live.compactHandoff {
            HStack(spacing: 5) {
                Button { live.expandHandoff() } label: {
                    HStack(spacing: 5) {
                        DiveMark(width: 20)
                        Text(handoffStatus)
                            .font(.system(size: 12, weight: .semibold)).lineLimit(1).fixedSize()
                    }.frame(minWidth: 84, minHeight: 32).contentShape(Rectangle())
                }.help("Type a follow-up").accessibilityLabel("Type a follow-up in Live").accessibilityValue(handoffStatus)
                if live.allowDesktop {
                    screenButton.font(.system(size: 13))
                }
                Button { live.stop() } label: {
                    Image(systemName: "stop.circle.fill").font(.system(size: 19))
                        .frame(width: 28, height: 32).contentShape(Rectangle())
                }.help("End Live").accessibilityLabel("End Live")
            }
            .padding(.leading, 10).padding(.trailing, 3)
            .foregroundStyle(.white).buttonStyle(.plain)
            .background(TideCapsule(busy: live.working || live.writing))
        } else {
            regular(typing)
        }
    }

    private func regular(_ typing: Bool) -> some View {
        VStack(spacing: 8) {
            HStack(spacing: typing ? 0 : 6) {
                if typing { textInput } else { voiceInput }
                if live.allowDesktop {
                    screenButton.font(.system(size: 13))
                }
                Button { live.stop() } label: {
                    Image(systemName: "stop.circle.fill").font(.system(size: 25))
                        .frame(width: typing ? 40 : 36, height: 36).contentShape(Rectangle())
                }.accessibilityLabel("End Live").help("End Live")
            }
            .padding(.trailing, typing ? 4 : 0)
            .frame(width: typing ? 424 : Self.panelWidth - 16, height: typing ? 46 : 36)
            .background(TideCapsule(busy: live.working))
            .shadow(color: .black.opacity(0.16), radius: 5, y: 3)
            .contextMenu {
                Button("Home") { ScubadiveHome.shared.show() }
                Button("Edit Canvas…") { LiveWorkspace.shared.show() }
                Button("Hide drawings") {
                    LiveWorkspace.shared.hide()
                    LiveAnnotation.clear()
                }
                Button("History") { ScubadiveHome.shared.show(.history) }
                Button("Settings…") { ScubadiveHome.shared.show(.settings) }
            }
            if typing || live.standardAudio { details }
        }
        .frame(maxHeight: .infinity, alignment: .top)
        .buttonStyle(.plain).foregroundStyle(.white).environment(\.colorScheme, .dark)
        .offset(y: appeared || reduceMotion ? 0 : -3)
        .opacity(appeared || reduceMotion ? 1 : 0)
        .animation(reduceMotion ? nil : .easeOut(duration: 0.24), value: appeared)
        .animation(reduceMotion ? nil : .easeInOut(duration: 0.18), value: typing)
        .onAppear {
            appeared = true
            if typing && live.phase == .talking && live.review == nil { LiveHUD.shared.focusComposer(); focused = true }
        }
        .onChange(of: typing) { _, value in focused = value && live.canSubmitText }
        .onChange(of: live.phase) { _, phase in
            if phase == .talking, typing { LiveHUD.shared.focusComposer(); focused = true }
        }
        .onChange(of: live.canSubmitText) { _, ready in
            if !ready { focused = false; LiveHUD.shared.releaseComposer() }
        }
    }
}

private struct LiveCaptions: View {
    @ObservedObject var live: LiveSession
    @AppStorage("live.showCaptions") private var showCaptions = true
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @State private var heard = false
    @State private var reply = false
    @State private var lastInput = Date.distantPast
    @State private var lastOutput = Date.distantPast

    var body: some View {
        let style = live.captionStyle
        let alignment: Alignment = style.x < 34 ? .leading : style.x > 66 ? .trailing : .center
        VStack(alignment: alignment.horizontal, spacing: 4) {
            if live.textMode {
                if !live.compactHandoff && !live.heard.isEmpty { BadgeCaption(text: live.heard, user: true, style: style) }
                if !live.spoken.isEmpty { BadgeCaption(text: live.spoken, user: false, expanded: true, style: style) }
            } else if live.writtenReplies {
                if !live.spoken.isEmpty { BadgeCaption(text: live.spoken, user: false, expanded: true, style: style) }
            } else if showCaptions {
                if heard { BadgeCaption(text: live.heard, user: true, style: style) }
                if reply { BadgeCaption(text: live.spoken, user: false, style: style) }
            }
        }
        .padding(.vertical, 6)
        .frame(maxWidth: .infinity, maxHeight: .infinity,
               alignment: Alignment(horizontal: alignment.horizontal,
                                    vertical: style.y < 34 ? .top : style.y > 66 ? .bottom : .center))
        .animation(reduceMotion ? nil : .easeInOut(duration: 0.19), value: heard)
        .animation(reduceMotion ? nil : .easeInOut(duration: 0.19), value: reply)
        .onChange(of: showCaptions) { _, _ in
            heard = false
            reply = false
        }
        .onChange(of: live.heard) { _, value in
            guard showCaptions && !live.writtenReplies else { return }
            heard = !value.isEmpty
            lastInput = Date()
        }
        .onChange(of: live.spoken) { _, value in
            guard showCaptions && !live.writtenReplies else { return }
            reply = !value.isEmpty
            lastOutput = Date()
        }
        .task(id: lastInput) {
            guard heard else { return }
            // Let both lines coexist during interruptions. Once the user
            // pauses, move the reply up into the space left by their words.
            do {
                try await Task.sleep(for: .milliseconds(850))
                if !reply { try await Task.sleep(for: .milliseconds(1300)) }
                heard = false
            } catch {}
        }
        .task(id: lastOutput) {
            guard reply else { return }
            if lastInput.timeIntervalSinceNow < -0.85 { heard = false }
            // Time from the last fragment. Incoming speech has its own timer.
            let seconds = min(14, max(7, 2 + Double(live.spoken.count) / 14))
            do { try await Task.sleep(for: .seconds(seconds)) } catch { return }
            reply = false
        }
    }
}

private struct BadgeCaption: View {
    let text: String
    let user: Bool
    var expanded = false
    var style = CaptionStyle()

    private func contrasting(_ paint: CanvasPaint) -> Color {
        let rgb = UInt32(paint.svg.dropFirst(), radix: 16) ?? 0
        func linear(_ component: UInt32) -> Double {
            let c = Double(component & 255) / 255
            return c <= 0.04045 ? c / 12.92 : pow((c + 0.055) / 1.055, 2.4)
        }
        let luminance = 0.2126 * linear(rgb >> 16) + 0.7152 * linear(rgb >> 8) + 0.0722 * linear(rgb)
        return luminance > 0.179 ? .black : .white
    }

    var body: some View {
        if !text.isEmpty {
            let ink = style.ink?.color ?? style.background.map(contrasting) ?? (user ? Color.white : Color.diveInk)
            let background = style.background?.color ?? style.ink.map(contrasting) ?? (user ? Color.diveInk : .white)
            HStack(spacing: 9) {
                Text(verbatim: String(text.suffix(expanded ? 360 : 84)))
                    .accessibilityLabel((user ? "You, " : "Live, ") + text)
                    .font(.system(size: style.size > 0 ? CGFloat(style.size) : (expanded ? 16 : 18), weight: .medium))
                    .foregroundStyle(ink).lineLimit(expanded ? 9 : 2).truncationMode(.head)
            }
            .accessibilityElement(children: .combine)
            .padding(.horizontal, 15).padding(.vertical, 7)
            .background(background,
                        in: RoundedRectangle(cornerRadius: 19, style: .continuous))
            .shadow(color: .black.opacity(0.18), radius: 4, y: 2)
            .padding(.horizontal, 12)
            .transition(.opacity)
        }
    }
}

private struct BadgeBubble: View {
    let muted: Bool
    let phase: Double
    let pop: Double
    let speaking: Bool
    let onMute: () -> Void

    var body: some View {
        Button(action: onMute) {
            WaterBadge(phase: phase, pop: pop, active: speaking)
                .saturation(muted ? 0.12 : 1)
                .scaleEffect(0.78)
                .frame(width: 52, height: 52).contentShape(RoundedRectangle(cornerRadius: 11))
        }
        .buttonStyle(.plain)
        .accessibilityLabel(muted ? "Unmute microphone" : "Mute microphone")
    }
}

private struct StopDisc: View {
    let action: () -> Void

    var body: some View {
        Button(action: action) {
            RoundedRectangle(cornerRadius: 2.2).fill(.black).frame(width: 10, height: 10)
                .frame(width: 27, height: 27)
                .background(.white, in: Circle())
                .frame(width: 40, height: 40).contentShape(Rectangle())
        }
        .buttonStyle(.plain).accessibilityLabel("End Live").help("End Live")
    }
}

private struct SpeakerControl: View {
    let quiet: Bool
    let action: () -> Void

    var body: some View {
        Button(action: action) {
            Image(systemName: quiet ? "speaker.slash.fill" : "speaker.wave.2.fill")
                .font(.system(size: 14, weight: .medium))
                .frame(width: 40, height: 40).contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .accessibilityLabel(quiet ? "Unmute replies" : "Mute replies")
        .help(quiet ? "Unmute spoken replies on this Mac" : "Mute spoken replies on this Mac")
    }
}

private struct BadgeControls: View {
    let muted: Bool
    let status: String
    let allowDesktop: Bool
    var connecting = false
    var busy = false
    var quietReplies = false
    var onSpeaker: () -> Void = {}
    let onMute: () -> Void
    let onStop: () -> Void
    let onType: () -> Void
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    var body: some View {
        HStack(spacing: 3) {
            Button(action: onMute) {
                Image(systemName: muted ? "mic.slash.fill" : "mic.fill")
                    .font(.system(size: 15, weight: .medium))
                    .frame(width: 40, height: 40).contentShape(Rectangle())
            }
            .buttonStyle(.plain).accessibilityLabel(muted ? "Unmute microphone" : "Mute microphone")
            .help(muted ? "Unmute microphone" : "Mute microphone")
            SpeakerControl(quiet: quietReplies, action: onSpeaker)
            if allowDesktop {
                Label(connecting ? "Starting video…" : "Sharing primary screen", systemImage: "display")
                    .font(.system(size: 12, weight: .semibold)).foregroundStyle(.white).fixedSize()
            }
            Button(action: onType) {
                Text(connecting ? "Connecting…" : status == "Your turn" ? status : muted ? "Type a message" : "Talk or type")
                    .font(.system(size: 15, weight: .medium)).lineLimit(1)
                    .frame(maxWidth: .infinity, minHeight: 40, alignment: .leading)
                    .contentShape(Rectangle())
            }
            .buttonStyle(.plain).disabled(busy || connecting).accessibilityLabel(connecting ? "Connecting" : "Type a message")
            StopDisc(action: onStop)
        }
        .foregroundStyle(.white)
        .padding(.horizontal, 2)
        .frame(width: controlWidth(sharing: allowDesktop), height: 40)
        .background(TideCapsule(busy: busy))
        .animation(reduceMotion ? nil : .easeInOut(duration: 0.18), value: busy)
    }
}

/// Shared with the companion and website. Decode once, including on the
/// animation timeline. The menu bar status item keeps its template tint.
struct ScubadiveAvatar: View {
    private static let icon = Bundle.main.url(forResource: "LiveMask", withExtension: "png")
        .flatMap { NSImage(contentsOf: $0) }
    let size: CGFloat

    var body: some View {
        Image(nsImage: Self.icon ?? NSApp.applicationIconImage)
            .resizable().interpolation(.high).scaledToFit()
            .frame(width: size, height: size)
            .shadow(color: .black.opacity(0.18), radius: size * 0.1, y: size * 0.05)
            .accessibilityHidden(true)
    }
}

@MainActor private final class NotchState: ObservableObject {
    @Published var expanded = false
    @Published var menuOpen = false
}

private struct NotchView: View {
    let layout: NotchLayout
    @ObservedObject var state: NotchState
    @ObservedObject var live: LiveSession
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    var body: some View {
        VStack(spacing: 0) {
            HStack(spacing: 0) {
                DiveMark(width: min(24, layout.height - 4))
                    .scaleEffect(state.expanded && !reduceMotion ? 1.08 : 1)
                    .frame(width: NotchLayout.wing, height: layout.height)
                    .accessibilityHidden(true).allowsHitTesting(false)
                Color.clear.frame(width: layout.gap, height: layout.height)
                HStack(spacing: 3) {
                    if live.phase == .idle {
                        Circle().fill(Color.diveSun)
                            .frame(width: 6, height: 6)
                            .shadow(color: .diveSun.opacity(0.8), radius: 5)
                            .accessibilityLabel("Scubadive ready")
                    } else if live.offscreen {
                        Image(systemName: "rectangle.on.rectangle").font(.caption)
                        Circle().fill(live.needsDesktop ? Color.orange : Color.diveSun).frame(width: 6, height: 6)
                            .accessibilityLabel("Separate workspace")
                    } else if live.phase == .closing {
                        ProgressView().controlSize(.small).accessibilityLabel("Ending Live")
                    } else {
                        if live.allowDesktop {
                            Image(systemName: "display").font(.caption2).foregroundStyle(.white)
                                .accessibilityLabel(live.phase == .talking ? "Sharing primary screen" : "Starting video…")
                        }
                        Image(systemName: live.phase == .connecting ? "ellipsis" : live.muted ? "mic.slash.fill" : "waveform")
                            .symbolEffect(.variableColor.iterative, isActive: !reduceMotion && !live.muted)
                            .foregroundStyle(live.muted ? Color.white.opacity(0.7) : .diveSun)
                            .accessibilityLabel(live.phase == .connecting ? "Connecting" : live.muted ? "Muted" : "Live")
                    }
                }.font(.system(size: 12, weight: .semibold)).frame(width: NotchLayout.wing)
            }.frame(height: layout.height)
            controlArea
                .frame(width: layout.frame(expanded: true).width - 24, height: NotchLayout.controlsHeight)
                .offset(y: state.expanded || reduceMotion ? 0 : -8)
                .opacity(state.expanded ? 1 : 0)
                .allowsHitTesting(state.expanded)
                .accessibilityHidden(!state.expanded)
        }
        .fixedSize(horizontal: false, vertical: true)
        .foregroundStyle(.white).environment(\.colorScheme, .dark)
        .frame(width: layout.frame(expanded: state.expanded).width,
               height: layout.frame(expanded: state.expanded).height, alignment: .top)
        .background {
            // Black at the physical camera. Only tint the surface below the cutout.
            LinearGradient(colors: [.black, .black, Color(red: 0.02, green: 0.09, blue: 0.21)],
                           startPoint: .top, endPoint: .bottom)
                .frame(height: layout.height + NotchLayout.controlsHeight)
                .frame(maxHeight: .infinity, alignment: .top)
        }
        .clipShape(UnevenRoundedRectangle(bottomLeadingRadius: state.expanded ? 20 : 10,
                                          bottomTrailingRadius: state.expanded ? 20 : 10))
        .animation(reduceMotion ? nil : .spring(duration: state.expanded ? 0.27 : 0.20, bounce: 0),
                   value: state.expanded)
        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .top)
    }

    private var sharingStatus: String {
        if let device = live.iPhone { return device.handsFree ? "iPhone · Hands-free" : "iPhone · Review each action" }
        if live.allowDesktop {
            guard live.phase == .talking else { return "Starting video…" }
            return live.fromPhone ? "Sharing primary screen · iPhone" : "Sharing primary screen"
        }
        return live.standardAudio ? "Audio only · Try headphones" : "Screen sharing off"
    }

    private var controlArea: some View {
        VStack(spacing: 0) {
            if live.phase == .idle || live.phase == .closing {
                NotchLauncher(live: live, access: ScubadiveHome.shared.access, state: state)
            } else {
                HStack(spacing: 3) {
                    Button { live.toggleMute() } label: {
                        Image(systemName: live.muted ? "mic.slash.fill" : "mic.fill")
                            .foregroundStyle(live.muted ? Color.white.opacity(0.7) : .diveSun)
                            .frame(width: 40, height: 40).contentShape(Rectangle())
                    }
                    .accessibilityLabel(live.muted ? "Unmute microphone" : "Mute microphone")
                    .help(live.muted ? "Unmute microphone" : "Mute microphone")
                    SpeakerControl(quiet: live.quietReplies) { live.quietReplies.toggle() }
                    Text("Live on iPhone")
                        .frame(maxWidth: .infinity, alignment: .leading)
                    NotchMenuButton(state: state).disabled(live.review != nil)
                    StopDisc { live.stop() }
                }
                .font(.system(size: 15, weight: .semibold)).buttonStyle(.plain)
                .padding(.horizontal, 4).frame(height: 40)
                .background(TideCapsule(busy: live.working))
                HStack {
                    Text(sharingStatus).foregroundStyle(.white.opacity(0.88))
                    Spacer()
                    TimelineView(.periodic(from: .now, by: 1)) { _ in
                        Text(live.callTime).monospacedDigit()
                            .foregroundStyle(live.endingSoon ? Color.orange : .white)
                    }
                }
                .padding(.horizontal, 9).font(.system(size: 12)).frame(height: 28)
            }
        }
    }
}

private struct IdleBubble: View {
    @ObservedObject var state: NotchState

    var body: some View {
        Button { state.menuOpen.toggle() } label: {
            FloatingDrop().scaleEffect(0.82)
                .frame(width: 56, height: 56).contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .accessibilityLabel("Scubadive menu")
        .help("Scubadive menu")
        .popover(isPresented: $state.menuOpen, arrowEdge: .top) {
            ControlPanel(session: .shared, live: .shared)
        }
    }
}

private struct NotchMenuButton: View {
    @ObservedObject var state: NotchState

    var body: some View {
        Button { state.menuOpen.toggle() } label: {
            Image(systemName: "ellipsis.circle")
                .font(.system(size: 18, weight: .medium))
                .frame(width: 40, height: 40).contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .accessibilityLabel("Scubadive menu")
        .help("Scubadive menu")
        .popover(isPresented: $state.menuOpen, arrowEdge: .top) {
            ControlPanel(session: .shared, live: .shared, fromNotch: true)
        }
    }
}

private struct NotchLauncher: View {
    @ObservedObject var live: LiveSession
    @ObservedObject var access: LiveAccess
    @ObservedObject var state: NotchState

    var body: some View {
        let closing = live.phase == .closing
        HStack(spacing: 8) {
            Button { LiveHUD.shared.startFromNotch() } label: {
                HStack(spacing: 9) {
                    HStack(spacing: 2) {
                        ForEach([6, 12, 17, 10, 5], id: \.self) { height in
                            Capsule().fill(Color.diveInk).frame(width: 2, height: CGFloat(height))
                        }
                    }.accessibilityHidden(true)
                    Text(closing ? "Ending Live…" : access.ready ? "Start Live" : "Set up Live")
                    Spacer()
                    if !closing {
                        Image(systemName: access.ready ? "play.circle.fill" : "arrow.right.circle.fill")
                            .font(.system(size: 21))
                    }
                }
                .font(.system(size: 15, weight: .semibold))
                .foregroundStyle(Color.diveInk)
                .padding(.leading, 14).padding(.trailing, 9).frame(height: 38)
                .background(LinearGradient(colors: [Color(red: 1, green: 0.91, blue: 0.44), .diveSun], startPoint: .topLeading, endPoint: .bottomTrailing), in: Capsule())
                .contentShape(Capsule())
            }
            .disabled(closing)
            Button { ScubadiveHome.shared.show(.settings) } label: {
                Image(systemName: "gearshape").font(.system(size: 17))
                    .frame(width: 40, height: 40).background(Color.diveInk, in: Circle())
            }.accessibilityLabel("Live settings")
            NotchMenuButton(state: state)
        }.buttonStyle(.plain)
        HStack {
            if closing { Text("Microphone off") }
            else if !access.ready { Text("Save an OpenAI API key in Settings") }
            else {
                Text(live.iPhone != nil ? "Sharing iPhone" : live.handsFree ? "Primary screen · Hands-free" : live.allowDesktop ? "Sharing primary screen" : "Screen sharing off")
                    .foregroundStyle(Color.white.opacity(0.85))
            }
        }
        .font(.system(size: 12)).foregroundStyle(.white.opacity(0.88))
        .frame(maxWidth: .infinity, minHeight: 28, alignment: .leading).padding(.horizontal, 9)
    }
}

private struct TaskScreenView: View {
    @ObservedObject var live: LiveSession
    @ObservedObject private var workspace = LiveWorkspace.shared
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @State private var entered = false

    var body: some View {
        GeometryReader { area in
            let compact = area.size.height < 80
            let surface = RoundedRectangle(cornerRadius: compact ? 24 : 22, style: .continuous)
            Group {
                if live.taskScreen == .offer { offer }
                else if compact { minimized }
                else { preview }
            }
            .frame(maxWidth: .infinity, maxHeight: .infinity)
            .background(Color.diveInk.opacity(0.97), in: surface)
            .background(.ultraThinMaterial, in: surface)
            .overlay(surface.strokeBorder(.white.opacity(0.22)))
            .scaleEffect(entered || reduceMotion ? 1 : 0.97, anchor: .top)
            .opacity(entered || reduceMotion ? 1 : 0)
            .onAppear { withAnimation(.easeOut(duration: 0.16)) { entered = true } }
        }
        .font(.system(size: 13, weight: .medium))
        .foregroundStyle(.white).buttonStyle(.plain)
        .environment(\.colorScheme, .dark)
    }

    private var offer: some View {
        HStack(spacing: 12) {
            Text("Free up your Mac?")
                .font(.system(size: 14, weight: .medium)).lineLimit(1).minimumScaleFactor(0.8)
            Spacer(minLength: 0)
            Button { live.moveTask() } label: {
                Label("Give it a screen", systemImage: "rectangle.on.rectangle")
                    .fontWeight(.semibold).foregroundStyle(.black)
                    .padding(.horizontal, 14).frame(height: 32).background(.white, in: Capsule())
            }
            .disabled(!live.canMoveTask)
            .help("Pause Mac video and input. Continue in the reader, Canvas and connected tools.")
            Button("Not now") { live.dismissOffer() }.frame(height: 32)
        }.padding(.horizontal, 19)
    }

    private var state: String {
        live.needsDesktop ? "Needs your Mac" : "Workspace"
    }

    private var minimized: some View {
        HStack {
            Button { LiveHUD.shared.previewTask(true) } label: {
                Label(state, systemImage: "rectangle.on.rectangle")
                    .foregroundStyle(live.needsDesktop ? Color.orange : .diveSun)
                    .frame(maxWidth: .infinity, minHeight: 34).contentShape(Rectangle())
            }.help("Show separate workspace")
            stop
        }.padding(.horizontal, 7)
    }

    private var stop: some View {
        Button { live.stop() } label: {
            Label("Stop", systemImage: "stop.fill")
                .font(.system(size: 12, weight: .semibold)).foregroundStyle(.black)
                .padding(.horizontal, 12).frame(height: 30).background(.white, in: Capsule())
        }.help("End Live")
    }

    private var preview: some View {
        VStack(spacing: 10) {
            HStack(spacing: 12) {
                Button { LiveHUD.shared.previewTask(false) } label: {
                    Image(systemName: "chevron.up").frame(width: 26, height: 30).contentShape(Rectangle())
                }.help("Collapse workspace")
                Circle().fill(live.needsDesktop ? Color.orange : Color.diveSun).frame(width: 7, height: 7)
                Text(state).fontWeight(.semibold)
                Spacer(minLength: 0)
                if !live.textMode && !live.fromPhone {
                    Button { LiveHUD.shared.previewTask(true); live.setTextMode(true) } label: {
                        Image(systemName: "keyboard").frame(width: 26, height: 30)
                    }.help("Switch to text")
                    Button { live.toggleMute() } label: {
                        Image(systemName: live.muted ? "mic.slash.fill" : "mic.fill").frame(width: 26, height: 30)
                    }.help(live.muted ? "Unmute microphone" : "Mute microphone")
                }
                Button { live.bringTaskHere() } label: {
                    Label("Bring it here", systemImage: "display")
                        .padding(.horizontal, 12).frame(height: 30).background(.white.opacity(0.12), in: Capsule())
                }.disabled(!live.canBringBack).help("Resume primary screen sharing and Mac actions")
                stop
            }.padding(.horizontal, 4)
            HStack(spacing: 12) {
                if let image = workspace.readerImage {
                    Image(nsImage: image).resizable().scaledToFit()
                        .frame(maxWidth: .infinity, maxHeight: .infinity)
                        .background(.white, in: RoundedRectangle(cornerRadius: 10))
                        .clipShape(RoundedRectangle(cornerRadius: 10))
                        .accessibilityLabel("Reader preview")
                }
                if let canvas = live.taskCanvas {
                    ScrollView {
                        VStack(alignment: .leading, spacing: 9) {
                            Text(verbatim: canvas.title).font(.title3.bold())
                            if !canvas.drawing.isEmpty { CanvasSketch(marks: canvas.drawing) }
                            if !canvas.text.isEmpty { Text(verbatim: canvas.text) }
                            ForEach(canvas.items.indices, id: \.self) { i in
                                HStack(alignment: .firstTextBaseline, spacing: 9) {
                                    if canvas.style == .checklist { Image(systemName: "circle") }
                                    else { Text("\(i + 1).") }
                                    Text(verbatim: canvas.items[i])
                                }
                            }
                        }.frame(maxWidth: .infinity, alignment: .leading).padding(18)
                    }.foregroundStyle(Color(white: 0.12))
                        .background(Color(white: 0.98), in: RoundedRectangle(cornerRadius: 10))
                }
                if live.taskCanvas == nil && workspace.readerImage == nil {
                    VStack(spacing: 12) {
                        DiveMark(width: 42)
                        if !live.working && live.taskActivity.isEmpty && live.taskReply.isEmpty {
                            Text("Ready for your next request")
                        }
                        ForEach(live.taskActivity.indices, id: \.self) { i in
                            Text(verbatim: live.taskActivity[i])
                                .foregroundStyle(.white.opacity(i == live.taskActivity.count - 1 ? 1 : 0.65))
                        }
                    }.frame(maxWidth: .infinity, maxHeight: .infinity)
                }
            }
            .padding(12)
            .frame(maxWidth: .infinity, maxHeight: .infinity)
            .background(OceanBackdrop(paused: true).overlay(Color.diveInk.opacity(0.65)))
            .clipShape(RoundedRectangle(cornerRadius: 14))
            if !live.taskReply.isEmpty || !live.spoken.isEmpty {
                ScrollView {
                    Text(verbatim: live.taskReply.isEmpty ? live.spoken : live.taskReply)
                        .frame(maxWidth: .infinity, alignment: .leading).textSelection(.enabled)
                }.frame(maxHeight: 55).padding(.horizontal, 6)
            }
            Text("Mac video and input paused. Bringing it here resumes both.")
                .font(.system(size: 12)).foregroundStyle(.white.opacity(0.78))
        }.padding(12)
    }
}
