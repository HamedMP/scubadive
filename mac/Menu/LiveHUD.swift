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

    private func remove(_ panel: BadgePanel?) {
        panel?.delegate = nil
        panel?.orderOut(nil)
        panel?.contentView = nil
        panel?.close()
    }

    func hide() {
        notchState.menuOpen = false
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

    @objc private func position() {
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
            if !bar.isVisible { bar.orderFrontRegardless() }
            if let bubble, !compact, !bubble.isVisible { bubble.orderFrontRegardless() }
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
            let height: CGFloat = textMode || reading ? 266 : 122
            if captions.frame.height != height { captions.setContentSize(NSSize(width: 440, height: height)) }
            if captionTop - captions.frame.height >= screen.visibleFrame.minY {
                place(captions, captionTop)
                if !captions.isVisible { captions.orderFrontRegardless() }
            } else {
                captions.orderOut(nil)
            }
        }
    }
}

private func working(_ status: String) -> Bool {
    status == "Your turn" || status.hasPrefix("Working") || status.hasPrefix("Sharing")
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
        TimelineView(.animation(minimumInterval: 1.0 / 24, paused: reduceMotion || live.muted)) { time in
            let still = reduceMotion || live.muted
            let phase = still ? 0.35 : time.date.timeIntervalSinceReferenceDate / 3.2
            let pop = still ? 1 : min(1, max(0, time.date.timeIntervalSince(appeared) / 0.44))
            let speaking = !still && time.date.timeIntervalSince(lastSpeech) < 0.7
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
                      connecting: live.phase != .talking,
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
            ScubadiveAvatar(size: 50)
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
    // The mask ends 56 points below the top of its 72-point panel.
    static let voiceOffset: CGFloat = 68
    @ObservedObject var live: LiveSession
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
        if live.phase != .talking { return "Connecting…" }
        if live.status == "Your turn" || live.status == "Playing 2048" { return live.status }
        if live.working { return "Working…" }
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
            TextField("Message", text: $draft, prompt: Text(live.canSubmitText ? "Type a message" : status)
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
        .background(Color(red: 0.05, green: 0.13, blue: 0.21).opacity(0.82), in: Capsule())
        .overlay(Capsule().strokeBorder(.white.opacity(0.30)))
    }

    private var handoffStatus: String {
        if live.phase == .connecting { return "Starting…" }
        if live.writing { return "Writing…" }
        return live.working ? "Working…" : "Ask…"
    }

    private var sharingStatus: String {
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
        let typing = live.textMode
        if live.compactHandoff {
            HStack(spacing: 5) {
                Button { live.expandHandoff() } label: {
                    HStack(spacing: 5) {
                        DiveMark(width: 20, warm: true)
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
            .background(Color(white: 0.1).opacity(0.94), in: Capsule())
            .overlay(Capsule().strokeBorder(.white.opacity(0.2)))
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
            .background(Color(red: 0.09, green: 0.14, blue: 0.18).opacity(0.80), in: Capsule())
            .background(.ultraThinMaterial, in: Capsule())
            .overlay(RoundedRectangle(cornerRadius: typing ? 23 : 18, style: .circular)
                .strokeBorder(.white.opacity(0.37)))
            .shadow(color: .black.opacity(0.16), radius: 5, y: 3)
            .contextMenu {
                Button("Home") { ScubadiveHome.shared.show() }
                Button("Canvas") { LiveWorkspace.shared.show() }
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
        VStack(spacing: 4) {
            if live.textMode {
                if !live.compactHandoff && !live.heard.isEmpty { BadgeCaption(text: live.heard, user: true) }
                if !live.spoken.isEmpty { BadgeCaption(text: live.spoken, user: false, expanded: true) }
            } else if live.writtenReplies {
                if !live.spoken.isEmpty { BadgeCaption(text: live.spoken, user: false, expanded: true) }
            } else if showCaptions {
                if heard { BadgeCaption(text: live.heard, user: true) }
                if reply { BadgeCaption(text: live.spoken, user: false) }
            }
        }
        .padding(.top, 6)
        .frame(width: 440, height: live.textMode || live.writtenReplies ? 266 : 122, alignment: .top)
        .animation(reduceMotion ? nil : .easeInOut(duration: 0.19), value: heard)
        .animation(reduceMotion ? nil : .easeInOut(duration: 0.19), value: reply)
        .onChange(of: showCaptions) { _, _ in
            heard = false
            reply = false
        }
        .onChange(of: live.heard) { _, value in
            guard showCaptions && !live.writtenReplies else { return }
            if lastOutput.timeIntervalSinceNow < -0.75 { reply = false }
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
            do { try await Task.sleep(for: .seconds(5)) } catch { return }
            reply = false
        }
    }
}

private struct BadgeCaption: View {
    let text: String
    let user: Bool
    var expanded = false

    var body: some View {
        if !text.isEmpty {
            HStack(spacing: 9) {
                Text(verbatim: String(text.suffix(expanded ? 360 : 84)))
                    .accessibilityLabel((user ? "You, " : "Live, ") + text)
                    .font(.system(size: expanded ? 16 : 18, weight: .medium))
                    .foregroundStyle(user ? Color.white : Color(red: 0.05, green: 0.13, blue: 0.21)).lineLimit(expanded ? 9 : 2).truncationMode(.head)
            }
            .accessibilityElement(children: .combine)
            .padding(.horizontal, 15).padding(.vertical, 7)
            .background(user ? Color(white: 0.12).opacity(0.96) : .white,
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
            WaterBadge(phase: phase, pop: pop, speaking: speaking)
                .saturation(muted ? 0.12 : 1)
                .scaleEffect(0.78)
                .offset(y: muted ? 0 : CGFloat(sin(phase * 2 * .pi)) * 1.2)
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
    var quietReplies = false
    var onSpeaker: () -> Void = {}
    let onMute: () -> Void
    let onStop: () -> Void
    let onType: () -> Void
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    var body: some View {
        let busy = working(status)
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
                Text(connecting ? "Connecting…" : status == "Your turn" ? status : busy ? "Working" : muted ? "Type a message" : "Talk or type")
                    .font(.system(size: 15, weight: .medium)).lineLimit(1)
                    .frame(maxWidth: .infinity, minHeight: 40, alignment: .leading)
                    .contentShape(Rectangle())
            }
            .buttonStyle(.plain).disabled(busy || connecting).accessibilityLabel(connecting ? "Connecting" : busy ? "Working" : "Type a message")
            StopDisc(action: onStop)
        }
        .foregroundStyle(.white)
        .padding(.horizontal, 2)
        .frame(width: controlWidth(sharing: allowDesktop), height: 40)
        .background(Color(white: busy ? 0.12 : 0.33).opacity(busy ? 0.90 : 0.65), in: Capsule())
        .background(.ultraThinMaterial, in: Capsule())
        .overlay(Capsule().strokeBorder(.white.opacity(0.30), lineWidth: 0.8))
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

// Analytic spring and ballistic drops share the timeline with the idle
// bob. A settled value of 1 also makes reduced-motion previews deterministic.
struct WaterBadge: View {
    let phase: Double
    let pop: Double
    let speaking: Bool

    private var scale: CGFloat {
        guard pop < 1 else { return 1 }
        return CGFloat(1 - 0.18 * exp(-5 * pop) * cos(8 * pop))
    }

    var body: some View {
        ZStack {
            ScubadiveAvatar(size: 60)
                .scaleEffect(speaking ? 1.025 + 0.024 * sin(phase * 16 * .pi) : 1)
                .scaleEffect(scale)
                .offset(y: -8 * pow(1 - pop, 4))
                .opacity(min(1, pop * 4))
            if pop < 1 {
                ForEach(0..<8, id: \.self) { i in splash(i) }
            }
        }
        .accessibilityHidden(true)
    }

    private func splash(_ i: Int) -> some View {
        let t = min(1, max(0, (pop - 0.13 - Double(i % 3) * 0.035) / 0.78))
        let side = i.isMultiple(of: 2) ? -1.0 : 1.0
        let lift = [77.0, 63, 53, 78, 40, 32, 24, 49][i]
        let travel = [34.0, 56, 58, 39, 45, 54, 60, 39][i]
        return WaterDrop(size: i % 3 == 0 ? 8 : 5)
            .scaleEffect(0.6 + 0.5 * sin(.pi * t))
            .opacity(min(1, 3 * t, 3 * (1 - t)))
            .offset(x: side * (21 + travel * t), y: -7 - lift * t + 79 * t * t)
    }
}

private struct WaterDrop: View {
    let size: CGFloat

    var body: some View {
        Circle()
            .fill(RadialGradient(colors: [.white.opacity(0.13), .cyan.opacity(0.27),
                                          Color(red: 0, green: 0.65, blue: 0.85).opacity(0.63),
                                          .white.opacity(0.9)],
                                 center: .center, startRadius: size * 0.09, endRadius: size * 0.50))
            .overlay {
                Circle().trim(from: 0.57, to: 0.76)
                    .stroke(.white.opacity(0.95), style: StrokeStyle(lineWidth: size * 0.043, lineCap: .round))
                    .padding(size * 0.068)
                Circle().trim(from: 0.08, to: 0.29)
                    .stroke(.white.opacity(0.72), style: StrokeStyle(lineWidth: size * 0.032, lineCap: .round))
                    .padding(size * 0.042)
                Circle().fill(.white).frame(width: size * 0.074)
                    .offset(x: size * 0.16, y: -size * 0.39)
            }
            .frame(width: size, height: size)
            .shadow(color: .cyan.opacity(0.35), radius: size * 0.08)
    }
}

@MainActor private final class NotchState: ObservableObject {
    @Published var expanded = false
    @Published var menuOpen = false
}

/// The mask from our app icon, drawn directly on the glass at menu bar scale.
struct DiveMark: View {
    var width: CGFloat = 23
    var warm = false
    private var colors: [Color] {
        warm ? [Color(red: 1, green: 0.79, blue: 0.27), Color(red: 1, green: 0.29, blue: 0.02)] :
            [Color(red: 0.64, green: 1, blue: 0.91), .cyan]
    }
    var body: some View {
        Path { path in
            path.move(to: CGPoint(x: 7, y: 34))
            path.addCurve(to: CGPoint(x: 28, y: 16), control1: CGPoint(x: 7, y: 19), control2: CGPoint(x: 14, y: 16))
            path.addLine(to: CGPoint(x: 36, y: 16))
            path.addCurve(to: CGPoint(x: 57, y: 34), control1: CGPoint(x: 50, y: 16), control2: CGPoint(x: 57, y: 19))
            path.addCurve(to: CGPoint(x: 43, y: 48), control1: CGPoint(x: 57, y: 42), control2: CGPoint(x: 52, y: 48))
            path.addCurve(to: CGPoint(x: 32, y: 40), control1: CGPoint(x: 37, y: 48), control2: CGPoint(x: 37, y: 40))
            path.addCurve(to: CGPoint(x: 21, y: 48), control1: CGPoint(x: 27, y: 40), control2: CGPoint(x: 27, y: 48))
            path.addCurve(to: CGPoint(x: 7, y: 34), control1: CGPoint(x: 12, y: 48), control2: CGPoint(x: 7, y: 42))
            path.move(to: CGPoint(x: 17, y: 30))
            path.addQuadCurve(to: CGPoint(x: 24, y: 24), control: CGPoint(x: 17, y: 24))
        }
        .applying(CGAffineTransform(scaleX: width / 64, y: width / 64))
        .stroke(style: StrokeStyle(lineWidth: width * (warm ? 0.12 : 0.09), lineCap: .round, lineJoin: .round))
        .foregroundStyle(LinearGradient(colors: colors, startPoint: .top, endPoint: .bottom))
        .frame(width: width, height: width)
        .shadow(color: (warm ? Color.orange : .cyan).opacity(0.5), radius: warm ? 2 : 5)
        .accessibilityHidden(true)
    }
}

private struct NotchView: View {
    let layout: NotchLayout
    @ObservedObject var state: NotchState
    @ObservedObject var live: LiveSession
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    var body: some View {
        VStack(spacing: 0) {
            HStack(spacing: 0) {
                DiveMark(width: min(27, layout.height - 2))
                    .scaleEffect(state.expanded && !reduceMotion ? 1.08 : 1)
                    .frame(width: 48, height: layout.height)
                    .accessibilityHidden(true).allowsHitTesting(false)
                Color.clear.frame(width: layout.gap, height: layout.height)
                HStack(spacing: 3) {
                    if live.phase == .idle {
                        Circle().fill(Color(red: 0.4, green: 0.97, blue: 0.86))
                            .frame(width: 6, height: 6)
                            .shadow(color: .mint.opacity(0.8), radius: 5)
                            .accessibilityLabel("Scubadive ready")
                    } else if live.offscreen {
                        Image(systemName: "rectangle.on.rectangle").font(.caption)
                        Circle().fill(live.needsDesktop ? .orange : .mint).frame(width: 6, height: 6)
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
                            .foregroundStyle(live.muted ? Color.white.opacity(0.7) : .mint)
                            .accessibilityLabel(live.phase == .connecting ? "Connecting" : live.muted ? "Muted" : "Live")
                    }
                }.frame(width: 48)
            }.frame(height: layout.height)
            controlArea
                .frame(width: layout.frame(expanded: true).width - 32, height: 85)
                .offset(y: state.expanded || reduceMotion ? 0 : -8)
                .opacity(state.expanded ? 1 : 0)
                .allowsHitTesting(state.expanded)
                .accessibilityHidden(!state.expanded)
        }
        .fixedSize(horizontal: false, vertical: true)
        .foregroundStyle(.white).environment(\.colorScheme, .dark)
        .frame(width: layout.frame(expanded: state.expanded).width,
               height: layout.frame(expanded: state.expanded).height, alignment: .top)
        .background(.black)
        .clipShape(UnevenRoundedRectangle(bottomLeadingRadius: state.expanded ? 24 : 12,
                                          bottomTrailingRadius: state.expanded ? 24 : 12))
        .animation(reduceMotion ? nil : .spring(duration: state.expanded ? 0.27 : 0.20, bounce: 0),
                   value: state.expanded)
        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .top)
    }

    private var sharingStatus: String {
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
                            .foregroundStyle(live.muted ? Color.white.opacity(0.7) : .mint)
                            .frame(width: 40, height: 40).contentShape(Rectangle())
                    }
                    .accessibilityLabel(live.muted ? "Unmute microphone" : "Mute microphone")
                    .help(live.muted ? "Unmute microphone" : "Mute microphone")
                    SpeakerControl(quiet: live.quietReplies) { live.quietReplies.toggle() }
                    Text(working(live.status) ? "Working…" : "Live on iPhone")
                        .frame(maxWidth: .infinity, alignment: .leading)
                    NotchMenuButton(state: state).disabled(live.review != nil)
                    StopDisc { live.stop() }
                }
                .font(.system(size: 16, weight: .medium)).buttonStyle(.plain)
                .padding(.horizontal, 9).frame(height: 44)
                .background(Color(white: 0.14), in: Capsule())
                .padding(.top, 4)
                HStack {
                    Text(sharingStatus).foregroundStyle(.white.opacity(0.88))
                    Spacer()
                    TimelineView(.periodic(from: .now, by: 1)) { _ in
                        Text(live.callTime).monospacedDigit()
                            .foregroundStyle(live.endingSoon ? Color.orange : .white)
                    }
                }
                .padding(.horizontal, 9).font(.system(size: 13)).frame(height: 37)
            }
        }
    }
}

private struct IdleBubble: View {
    @ObservedObject var state: NotchState

    var body: some View {
        Button { state.menuOpen.toggle() } label: {
            ScubadiveAvatar(size: 44)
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
                HStack(spacing: 12) {
                    Image(systemName: "waveform").foregroundStyle(.mint)
                    Text(closing ? "Ending Live…" : access.ready ? "Start Live" : "Set up Live")
                    Spacer()
                    if !closing {
                        Image(systemName: access.ready ? "play.circle.fill" : "arrow.right.circle.fill")
                            .font(.system(size: 23)).foregroundStyle(.mint)
                    }
                }
                .font(.system(size: 16, weight: .medium))
                .padding(.leading, 14).padding(.trailing, 10).frame(height: 44)
                .background(Color(white: 0.14), in: Capsule())
                .contentShape(Capsule())
            }
            .disabled(closing)
            Button { ScubadiveHome.shared.show(.settings) } label: {
                Image(systemName: "gearshape").font(.system(size: 17))
                    .frame(width: 44, height: 44).background(Color(white: 0.14), in: Circle())
            }.accessibilityLabel("Live settings")
            NotchMenuButton(state: state)
        }.buttonStyle(.plain).padding(.top, 4)
        HStack {
            if closing { Text("Microphone off") }
            else if !access.ready { Text("Save an OpenAI API key in Settings") }
            else {
                Text(live.handsFree ? "Primary screen · Hands-free" : live.allowDesktop ? "Sharing primary screen" : "Screen sharing off")
                    .foregroundStyle(Color.white.opacity(0.85))
            }
        }
        .font(.system(size: 13)).foregroundStyle(.white.opacity(0.85))
        .frame(maxWidth: .infinity, minHeight: 37, alignment: .leading).padding(.horizontal, 9)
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
            .background(Color(white: 0.08).opacity(0.69), in: surface)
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
            Text("Still working. Free up your Mac?")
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
        live.needsDesktop ? "Needs your Mac" : live.working ? "Working" : "Workspace"
    }

    private var minimized: some View {
        HStack {
            Button { LiveHUD.shared.previewTask(true) } label: {
                Label(state, systemImage: "rectangle.on.rectangle")
                    .foregroundStyle(live.needsDesktop ? Color.orange : .mint)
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
                Circle().fill(live.needsDesktop ? .orange : .mint).frame(width: 7, height: 7)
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
                        if live.taskActivity.isEmpty && live.taskReply.isEmpty {
                            Text(live.working ? "Working on your request…" : "Ready for your next request")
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
            .background(OceanBackdrop(paused: true))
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
