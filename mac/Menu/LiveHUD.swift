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

@MainActor final class LiveHUD: NSObject, NSWindowDelegate {
    static let shared = LiveHUD()
    private var notch: BadgePanel?
    private let notchState = NotchState()
    private var layout: NotchLayout?
    private var hoverTimer: Timer?
    private var changedAt: TimeInterval?
    private var bubble: BadgePanel?
    private var controls: BadgePanel?
    private var editor: BadgePanel?
    private var approval: BadgePanel?
    private var statusObserver: AnyCancellable?
    private var captions: BadgePanel?
    private var reviewObserver: AnyCancellable?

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
        panel.sharingType = .none
        panel.animationBehavior = .none
        panel.isReleasedWhenClosed = false
        let host = BadgeHost(rootView: view)
        host.sizingOptions = []
        panel.contentView = host
        return panel
    }

    func show() {
        let live = LiveSession.shared
        if controls == nil {
            bubble = panel(LiveBubble(live: live), width: 82, height: 58)
            controls = panel(LiveControls(live: live), width: 242, height: 35)
            captions = panel(LiveCaptions(live: live), width: 440, height: 86)
            captions?.ignoresMouseEvents = true
            statusObserver = live.$status.sink { [weak self] status in
                guard let self else { return }
                self.controls?.setContentSize(NSSize(width: controlWidth(status), height: 35))
                self.position()
            }
            reviewObserver = live.$review.sink { [weak self] review in
                guard let self else { return }
                self.remove(self.approval)
                self.approval = nil
                if let review {
                    self.endTyping()
                    self.setNotchTyping(false)
                    if review.approve == "Open browser" {
                        let id = review.id
                        self.approval = self.panel(BrowserPrompt { allow in
                            live.decide(id, allow: allow)
                        }, width: 292, height: 38)
                    } else {
                        let height = max(220, min(520, (NSScreen.screens.first?.visibleFrame.height ?? 720) - 200))
                        self.approval = self.panel(LiveReview(request: review),
                            width: review.preview == nil ? 412 : 580, height: review.preview == nil ? 174 : height)
                    }
                    if let notch = self.notch {
                        self.notchState.expanded = true
                        notch.ignoresMouseEvents = false
                    }
                }
                self.position()
                self.approval?.orderFrontRegardless()
            }
        }
        position()
        captions?.orderFrontRegardless()
        if layout == nil { showFloatingControls() }
    }

    fileprivate func beginTyping() {
        let live = LiveSession.shared
        guard controls != nil, editor == nil, live.phase == .talking, live.review == nil else { return }
        let input = panel(TypePrompt(live: live) { [weak self] text in
            self?.endTyping()
            if let text { live.submitText(text) }
        }, width: 424, height: 76)
        editor = input
        input.typing = true
        input.delegate = self
        controls?.orderOut(nil)
        position()
        input.makeKeyAndOrderFront(nil)
        bubble?.orderFrontRegardless()
    }

    func windowDidResignKey(_ notification: Notification) {
        guard let panel = notification.object as? BadgePanel else { return }
        if panel === editor { endTyping() }
        if panel === notch { setNotchTyping(false) }
    }

    private func endTyping() {
        guard let input = editor else { return }
        editor = nil
        remove(input)
        position()
        if layout == nil { showFloatingControls() }
    }

    private func showFloatingControls() {
        if editor == nil { controls?.orderFrontRegardless() }
        bubble?.orderFrontRegardless()
    }

    private func remove(_ panel: BadgePanel?) {
        panel?.delegate = nil
        panel?.orderOut(nil)
        panel?.contentView = nil
        panel?.close()
    }

    func hide() {
        clearNotch()
        reviewObserver = nil
        statusObserver = nil
        for panel in [editor, controls, captions, bubble, approval] { remove(panel) }
        editor = nil
        controls = nil
        captions = nil
        bubble = nil
        approval = nil
    }

    private func clearNotch() {
        hoverTimer?.invalidate()
        hoverTimer = nil
        changedAt = nil
        remove(notch)
        notch = nil
        layout = nil
        notchState.expanded = false
        notchState.typing = false
    }

    private func setNotchTyping(_ active: Bool) {
        guard let notch, notchState.typing != active else { return }
        notchState.typing = active
        notch.typing = active
        if active {
            notch.makeKeyAndOrderFront(nil)
        } else if notch.isKeyWindow {
            notch.orderOut(nil)
            notch.orderFrontRegardless()
        }
    }

    // Poll only during Live. Tracking the pointer position also works over
    // the camera cutout, where there is no visible view to receive a hover.
    @objc private func trackPointer() {
        guard let layout, let notch else { return }
        let expanded = notchState.expanded
        let inside = layout.contains(NSEvent.mouseLocation, expanded: expanded)
        let wanted = inside || notchState.typing || approval != nil || NSWorkspace.shared.isVoiceOverEnabled
        if wanted == expanded { changedAt = nil; return }
        let now = ProcessInfo.processInfo.systemUptime
        if changedAt == nil { changedAt = now }
        guard now - (changedAt ?? now) >= (wanted ? 0.08 : 0.32) else { return }
        changedAt = nil
        notch.ignoresMouseEvents = !wanted
        notchState.expanded = wanted
        if wanted && !NSWorkspace.shared.accessibilityDisplayShouldReduceMotion {
            let effect = CATransition()
            effect.type = .fade
            effect.duration = 0.16
            notch.contentView?.layer?.add(effect, forKey: "expand")
        }
        position()
    }

    private func updateNotch(on screen: NSScreen) {
        let next = NotchLayout(screen: screen.frame, inset: screen.safeAreaInsets.top,
                               left: screen.auxiliaryTopLeftArea, right: screen.auxiliaryTopRightArea)
        guard next != layout else { return }
        clearNotch()
        guard let next else { showFloatingControls(); return }
        layout = next
        if let input = editor { editor = nil; remove(input) }
        controls?.orderOut(nil)
        bubble?.orderOut(nil)
        let view = NotchView(layout: next, state: notchState, live: LiveSession.shared) { [weak self] in
            self?.setNotchTyping($0)
        }
        let frame = next.frame(expanded: false)
        let island = panel(view, width: frame.width, height: frame.height)
        island.atScreenEdge = true
        island.delegate = self
        island.level = NSWindow.Level(rawValue: NSWindow.Level.statusBar.rawValue + 1)
        island.ignoresMouseEvents = true
        island.contentView?.wantsLayer = true
        island.setFrame(frame, display: true)
        island.orderFrontRegardless()
        notch = island
        let timer = Timer(timeInterval: 0.08, target: self, selector: #selector(trackPointer), userInfo: nil, repeats: true)
        RunLoop.main.add(timer, forMode: .common)
        hoverTimer = timer
    }

    @objc private func position() {
        guard controls != nil, let screen = NSScreen.screens.first else { return }
        updateNotch(on: screen)
        guard let bar = editor ?? controls else { return }
        let top = min(screen.visibleFrame.maxY, screen.frame.maxY - screen.safeAreaInsets.top)
        func place(_ panel: BadgePanel?, _ y: CGFloat) {
            guard let panel else { return }
            panel.setFrameTopLeftPoint(NSPoint(x: round((layout?.center ?? screen.frame.midX) - panel.frame.width / 2), y: y))
        }
        let bottom: CGFloat
        if let layout, let notch {
            let frame = layout.frame(expanded: notchState.expanded)
            notch.setFrame(frame, display: true)
            bottom = frame.minY
        } else {
            place(bubble, top)
            place(bar, top - 48)
            bottom = top - 48 - bar.frame.height
        }
        place(approval, bottom - 6)
        place(captions, bottom - (approval.map { $0.frame.height + 6 } ?? 0))
    }
}

private func working(_ status: String) -> Bool {
    status.hasPrefix("Working") || status.hasPrefix("Sharing")
}

private func controlWidth(_ status: String) -> CGFloat { working(status) ? 160 : 242 }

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
            let pop = still ? 1 : min(1, max(0, time.date.timeIntervalSince(appeared) / 0.72))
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
                      connecting: live.phase == .connecting,
                      onMute: { live.toggleMute() }, onStop: { live.stop() },
                      onType: { LiveHUD.shared.beginTyping() })
    }
}

private struct BrowserPrompt: View {
    let decide: (Bool) -> Void

    var body: some View {
        HStack(spacing: 8) {
            WaterDrop(size: 10).accessibilityHidden(true)
            Text("Open browser?").font(.system(size: 13, weight: .medium))
            Button("Decline") { decide(false) }
            Button("Open") { decide(true) }.buttonStyle(.borderedProminent)
        }
        .frame(width: 292, height: 38)
        .background(.regularMaterial, in: Capsule())
    }
}

private struct TypePrompt: View {
    @ObservedObject var live: LiveSession
    let finish: (String?) -> Void
    @State private var draft = ""
    @FocusState private var focused: Bool
    private var message: String { draft.trimmingCharacters(in: .whitespacesAndNewlines) }

    var body: some View {
        VStack(spacing: 6) {
            HStack(spacing: 8) {
                TextField("Type a message", text: $draft)
                    .textFieldStyle(.plain).font(.system(size: 16)).focused($focused)
                    .onSubmit { if !message.isEmpty { finish(message) } }
                Button { finish(message) } label: { Image(systemName: "arrow.up.circle.fill").font(.title2) }
                    .buttonStyle(.plain).disabled(message.isEmpty).accessibilityLabel("Send")
                StopDisc { live.stop() }
            }
            HStack {
                TimelineView(.periodic(from: .now, by: 1)) { _ in
                    let left = max(0, live.secondsRemaining)
                    Text(String(format: "%d:%02d left", left / 60, left % 60)).monospacedDigit()
                }
                if live.allowDesktop { Label("Sharing screen", systemImage: "display") }
                Spacer()
                Button(live.muted ? "Unmute" : "Mute") { live.toggleMute() }
                Button("Cancel") { finish(nil) }
            }
            .font(.caption).buttonStyle(.plain).foregroundStyle(.secondary)
        }
        .padding(.horizontal, 15).frame(width: 424, height: 76)
        .background(.regularMaterial, in: RoundedRectangle(cornerRadius: 20))
        .onExitCommand { finish(nil) }
        .task { focused = true }
    }
}

private struct LiveCaptions: View {
    @ObservedObject var live: LiveSession
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @State private var user = false
    @State private var visible = false
    @State private var revision = 0

    var body: some View {
        BadgeCaption(text: visible ? (user ? live.heard : live.spoken) : "", user: user)
            .animation(reduceMotion ? nil : .easeOut(duration: 0.18), value: revision)
            .animation(reduceMotion ? nil : .easeOut(duration: 0.25), value: visible)
            .onChange(of: live.heard) { _, _ in update(true) }
            .onChange(of: live.spoken) { _, _ in update(false) }
            .task(id: revision) {
                guard visible else { return }
                do { try await Task.sleep(for: .seconds(6)) } catch { return }
                visible = false
            }
    }

    private func update(_ isUser: Bool) {
        user = isUser
        visible = true
        revision += 1
    }
}

private struct BadgeCaption: View {
    let text: String
    let user: Bool

    private var latest: String {
        var words = text.split(whereSeparator: { $0.isWhitespace }).suffix(13)
        while words.count > 1 && words.joined(separator: " ").count > 78 { words = words.dropFirst() }
        return String(words.joined(separator: " ").suffix(78))
    }

    var body: some View {
        ZStack(alignment: .top) {
            Color.clear
            if !latest.isEmpty {
                Text(verbatim: latest)
                    .font(.system(size: 18, weight: .regular))
                    .foregroundStyle(.black)
                    .multilineTextAlignment(.center).lineLimit(2).truncationMode(.head)
                    .contentTransition(.interpolate)
                    .padding(.horizontal, 21).padding(.vertical, 11)
                    .background(Color.white.opacity(user ? 0.86 : 0.97),
                                in: RoundedRectangle(cornerRadius: 24, style: .continuous))
                    .overlay(RoundedRectangle(cornerRadius: 24).stroke(.white.opacity(0.20), lineWidth: 0.8))
                    .shadow(color: .black.opacity(0.18), radius: 4, y: 2)
                    .padding(.horizontal, 12).padding(.top, 8)
                    .transition(.move(edge: .bottom).combined(with: .opacity))
                    .accessibilityLabel((user ? "You. " : "Live. ") + latest)
            }
        }
        .frame(width: 440, height: 86)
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
                .frame(width: 52, height: 52).contentShape(Circle())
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
                .background(.white, in: Circle()).contentShape(Circle())
        }
        .buttonStyle(.plain).accessibilityLabel("End Live").help("End Live")
    }
}

private struct BadgeControls: View {
    let muted: Bool
    let status: String
    let allowDesktop: Bool
    var connecting = false
    let onMute: () -> Void
    let onStop: () -> Void
    let onType: () -> Void
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    var body: some View {
        let busy = working(status)
        HStack(spacing: 6) {
            Button(action: onMute) {
                Image(systemName: muted ? "mic.slash.fill" : "mic.fill")
                    .font(.system(size: 15, weight: .medium))
                    .frame(width: 27, height: 27).contentShape(Circle())
            }
            .buttonStyle(.plain).accessibilityLabel(muted ? "Unmute" : "Mute")
            if allowDesktop {
                Image(systemName: "display").font(.system(size: 12, weight: .bold))
                    .foregroundStyle(.orange).accessibilityLabel("Sharing primary screen")
            }
            Button(action: onType) {
                Text(connecting ? "Connecting…" : busy ? "Working" : muted ? "Type a message" : "Talk or type")
                    .font(.system(size: 15, weight: .medium)).lineLimit(1)
                    .frame(maxWidth: .infinity, minHeight: 32, alignment: busy ? .center : .leading)
                    .contentShape(Rectangle())
            }
            .buttonStyle(.plain).disabled(busy || connecting).accessibilityLabel(connecting ? "Connecting" : busy ? "Working" : "Type a message")
            StopDisc(action: onStop)
        }
        .foregroundStyle(.white)
        .padding(.leading, 7).padding(.trailing, 4)
        .frame(width: controlWidth(status), height: 35)
        .background(Color(white: busy ? 0.12 : 0.33).opacity(busy ? 0.90 : 0.65), in: Capsule())
        .background(.ultraThinMaterial, in: Capsule())
        .overlay(Capsule().strokeBorder(.white.opacity(0.30), lineWidth: 0.8))
        .animation(reduceMotion ? nil : .easeInOut(duration: 0.18), value: busy)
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
        return CGFloat(1 - 0.82 * exp(-6.6 * pop) * cos(13.5 * pop))
    }

    var body: some View {
        ZStack {
            ZStack {
                WaterDrop(size: 63)
                    .scaleEffect(speaking ? 1.025 + 0.024 * sin(phase * 16 * .pi) : 1)
                    .shadow(color: .black.opacity(0.08), radius: 2.5, y: 1.5)
                AquaMask(phase: phase).scaleEffect(0.74).offset(y: 1)
            }
            .scaleEffect(scale)
            .offset(y: -24 * pow(1 - pop, 4))
            .opacity(min(1, pop * 7))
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

private struct Lens: Shape {
    func path(in rect: CGRect) -> Path {
        func p(_ x: CGFloat, _ y: CGFloat) -> CGPoint {
            CGPoint(x: rect.minX + rect.width * x / 80, y: rect.minY + rect.height * y / 50)
        }
        var path = Path()
        path.move(to: p(0, 27))
        path.addCurve(to: p(28, 0), control1: p(0, 6), control2: p(9, 0))
        path.addLine(to: p(52, 0))
        path.addCurve(to: p(80, 27), control1: p(71, 0), control2: p(80, 6))
        path.addCurve(to: p(60, 50), control1: p(80, 42), control2: p(74, 50))
        path.addCurve(to: p(40, 37), control1: p(47, 50), control2: p(47, 37))
        path.addCurve(to: p(20, 50), control1: p(33, 37), control2: p(33, 50))
        path.addCurve(to: p(0, 27), control1: p(6, 50), control2: p(0, 42))
        return path
    }
}

private struct AquaMask: View {
    let phase: Double

    var body: some View {
        ZStack {
            Lens()
                .fill(LinearGradient(colors: [Color(red: 0.72, green: 1, blue: 1),
                                              Color(red: 0.06, green: 0.88, blue: 0.95),
                                              Color(red: 0, green: 0.44, blue: 0.69)],
                                     startPoint: .top, endPoint: .bottom))
                .overlay(Lens().stroke(.white.opacity(0.82), lineWidth: 1.1))
                .frame(width: 76, height: 47)
                .shadow(color: .black.opacity(0.10), radius: 3, y: 1.5)
                .shadow(color: .cyan.opacity(0.38), radius: 7)
            Lens()
                .fill(LinearGradient(colors: [Color(red: 0, green: 0.33, blue: 0.63),
                                              Color(red: 0, green: 0.73, blue: 0.89),
                                              Color(red: 0.24, green: 1, blue: 0.92)],
                                     startPoint: .topLeading, endPoint: .bottomTrailing))
                .overlay {
                    ZStack {
                        Ellipse().fill(LinearGradient(colors: [.white.opacity(0.87), .white.opacity(0.05)],
                                                      startPoint: .top, endPoint: .bottom))
                            .frame(width: 74, height: 26).offset(y: -14)
                        Capsule().fill(.white.opacity(0.98)).frame(width: 16, height: 4)
                            .rotationEffect(.degrees(-39)).offset(x: -20, y: -9)
                        Circle().fill(.white.opacity(0.9)).frame(width: 3).offset(x: -28, y: -1)
                        Ellipse().fill(.white.opacity(0.6)).frame(width: 16, height: 3)
                            .rotationEffect(.degrees(-22)).offset(x: 20, y: 14)
                    }.frame(width: 67, height: 39).clipShape(Lens())
                }
                .overlay(Lens().stroke(Color(red: 0, green: 0.27, blue: 0.48).opacity(0.5), lineWidth: 1))
                .frame(width: 67, height: 39)
            ForEach(0..<4, id: \.self) { i in bubble(i) }
        }
    }

    private func bubble(_ index: Int) -> some View {
        let age = (phase + Double(index) * 0.25).truncatingRemainder(dividingBy: 1)
        let size = CGFloat(index == 1 ? 10 : index == 3 ? 5 : 7)
        let x = CGFloat(48 + 6 * sin(age * 5 + Double(index) * 2))
        return WaterDrop(size: size)
            .opacity(min(1, sin(.pi * age) * 2))
            .offset(x: x, y: CGFloat(-2 - age * 45))
    }
}

@MainActor private final class NotchState: ObservableObject {
    @Published var expanded = false
    @Published var typing = false
}

private struct NotchView: View {
    let layout: NotchLayout
    @ObservedObject var state: NotchState
    @ObservedObject var live: LiveSession
    let type: (Bool) -> Void
    @State private var draft = ""
    @FocusState private var focused: Bool
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    var body: some View {
        VStack(spacing: 0) {
            HStack(spacing: 0) {
                WaterBadge(phase: 0.35, pop: 1, speaking: false)
                    .scaleEffect(min(0.44, (layout.height - 6) / 63))
                    .frame(width: 48, height: layout.height)
                Color.clear.frame(width: layout.gap, height: layout.height)
                HStack(spacing: 3) {
                    if live.allowDesktop {
                        Image(systemName: "display").font(.caption2).foregroundStyle(.orange)
                            .accessibilityLabel("Sharing primary screen")
                    }
                    Image(systemName: live.phase == .connecting ? "ellipsis" : live.muted ? "mic.slash.fill" : "waveform")
                        .symbolEffect(.variableColor.iterative, isActive: !reduceMotion && !live.muted)
                        .foregroundStyle(live.muted ? Color.orange : .mint)
                        .accessibilityLabel(live.muted ? "Muted" : "Live")
                }.frame(width: 48)
            }.frame(height: layout.height)
            if state.expanded {
                HStack(spacing: 10) {
                    Button { live.toggleMute() } label: {
                        Image(systemName: live.muted ? "mic.slash.fill" : "mic.fill")
                            .foregroundStyle(live.muted ? Color.orange : .mint)
                            .frame(width: 30, height: 34).contentShape(Rectangle())
                    }.accessibilityLabel(live.muted ? "Unmute" : "Mute")
                    if state.typing {
                        TextField("Type a message", text: $draft)
                            .textFieldStyle(.plain).focused($focused)
                            .onSubmit {
                                let message = draft.trimmingCharacters(in: .whitespacesAndNewlines)
                                guard !message.isEmpty else { return }
                                draft = ""
                                type(false)
                                live.submitText(message)
                            }
                            .onExitCommand { draft = ""; type(false) }
                            .task { focused = true }
                    } else {
                        Button { type(true) } label: {
                            Text(live.phase == .connecting ? "Connecting…" : working(live.status) ? "Working" : live.muted ? "Mic off · Type a message" : "Talk or type")
                                .frame(maxWidth: .infinity, minHeight: 38, alignment: .leading).contentShape(Rectangle())
                        }.disabled(live.phase != .talking || working(live.status) || live.review != nil)
                    }
                    StopDisc { live.stop() }
                }
                .font(.system(size: 16, weight: .medium)).buttonStyle(.plain)
                .padding(.horizontal, 9).frame(height: 44)
                .background(Color(white: 0.14), in: Capsule())
                .padding(.top, 4)
                HStack {
                    Text(live.allowDesktop ? "Sharing primary screen" : "Screen sharing off")
                        .foregroundStyle(live.allowDesktop ? Color.orange : .white.opacity(0.8))
                    Spacer()
                    TimelineView(.periodic(from: .now, by: 1)) { _ in
                        let left = live.secondsRemaining
                        Text(live.phase == .connecting ? "Starting Live" : String(format: "%d:%02d left", left / 60, left % 60))
                            .monospacedDigit().foregroundStyle(left <= 60 ? Color.orange : .white)
                    }
                }
                .padding(.horizontal, 9).font(.system(size: 13)).frame(height: 37)
            }
        }
        .padding(.horizontal, state.expanded ? 16 : 0)
        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .top)
        .foregroundStyle(.white).environment(\.colorScheme, .dark)
        .background(.black, in: UnevenRoundedRectangle(bottomLeadingRadius: state.expanded ? 24 : 12,
                                                       bottomTrailingRadius: state.expanded ? 24 : 12))
    }
}
