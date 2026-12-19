import AppKit
import AVFoundation
import SwiftUI

private final class CursorTourPanel: NSPanel {
    override var canBecomeKey: Bool { true }
    override var canBecomeMain: Bool { false }
    override func cancelOperation(_ sender: Any?) { GettingStarted.shared.dismissTour() }
}

@MainActor final class GettingStarted {
    static let shared = GettingStarted()
    private var tour: CursorTourPanel?
    private static let offered = "home.offeredCursorTour"

    func show() { ScubadiveHome.shared.show(.guide) }

    // Only the ordinary, foreground launch can offer the tour. Keep the
    // normal Home experience for people upgrading an already configured Mac.
    func offerTour(access: LiveAccess) -> Bool {
        let defaults = UserDefaults.standard
        guard !defaults.bool(forKey: Self.offered), !Session.shared.dryRun,
              !CommandLine.arguments.contains("--background"),
              Bundle.main.bundleIdentifier == "dev.scubadive.menu" else { return false }
        defaults.set(true, forKey: Self.offered)
        guard access.presence == .missing, !Session.shared.trusted,
              defaults.persistentDomain(forName: "dev.scubadive.menu")?.keys
                .contains(where: { $0.hasPrefix("live.") }) != true else { return false }
        return present(.welcome)
    }

    func dismissTour() {
        tour?.orderOut(nil)
        tour = nil
    }

    @discardableResult
    func present(_ stage: CursorTourView.Stage) -> Bool {
        guard LiveSession.shared.phase == .idle, LiveShortcuts.shared.desktopActive,
              let screen = tour?.screen ?? NSScreen.main else { return false }
        let area = screen.visibleFrame
        let size = stage.size
        guard size.width <= area.width, size.height <= area.height else { return false }
        let origin = stage == .welcome
            ? NSPoint(x: area.midX - size.width / 2, y: area.midY - size.height / 2)
            : NSPoint(x: max(area.minX, area.maxX - size.width - 12),
                      y: max(area.minY, area.maxY - size.height - 24))
        dismissTour()
        ScubadiveHome.shared.close()
        let panel = CursorTourPanel(contentRect: NSRect(origin: origin, size: size).integral,
                                    styleMask: [.borderless, .nonactivatingPanel], backing: .buffered, defer: false)
        panel.isOpaque = false
        panel.backgroundColor = .clear
        panel.hasShadow = false
        panel.level = .floating
        panel.collectionBehavior = [.canJoinAllSpaces, .fullScreenAuxiliary, .ignoresCycle]
        panel.hidesOnDeactivate = false
        panel.isMovableByWindowBackground = true
        panel.title = "Welcome to Scubadive"
        let shortcuts = LiveShortcuts.shared
        let host = NSHostingView(rootView: CursorTourView(
            stage: stage, key: shortcuts.handoffKey, enabled: shortcuts.enabled, available: shortcuts.handoffAvailable,
            advance: { [weak self] in
                if !shortcuts.enabled { shortcuts.enabled = true }
                self?.present(.practice)
            },
            setup: { [weak self] in
                if stage == .practice { ScubadiveHome.shared.show(.settings) }
                else { self?.show() }
            },
            close: { [weak self] in
                self?.dismissTour()
                if stage == .welcome { ScubadiveHome.shared.show(.live) }
            })
            .onReceive(LiveSession.shared.$phase) { [weak self] phase in
                if phase != .idle { self?.dismissTour() }
            })
        host.sizingOptions = []
        panel.contentView = host
        tour = panel
        if stage == .welcome {
            panel.makeKeyAndOrderFront(nil)
        } else {
            // Let the user's editor keep focus. The existing Carbon shortcut
            // dismisses the coach when the real composer opens.
            if NSApp.isActive { NSApp.deactivate() }
            panel.orderFrontRegardless()
        }
        return true
    }
}

@MainActor struct CursorTourView: View {
    enum Stage {
        case welcome, practice
        var size: CGSize {
            self == .welcome ? CGSize(width: 580, height: 300) : CGSize(width: 404, height: 212)
        }
    }

    let stage: Stage
    let key: LiveKey
    let enabled: Bool
    let available: Bool
    let advance: () -> Void
    let setup: () -> Void
    let close: () -> Void
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @State private var entered = false

    private let ink = Color(red: 0.02, green: 0.12, blue: 0.17)
    private let mint = Color(red: 0.44, green: 0.97, blue: 0.88)
    private var conflict: Bool { enabled && !available }

    var body: some View {
        Group {
            if stage == .welcome { welcome } else { practice }
        }
        .buttonStyle(.plain)
        .foregroundStyle(.white)
        .environment(\.colorScheme, .dark)
        .shadow(color: .black.opacity(0.23), radius: 11, y: 5)
        .offset(y: entered || reduceMotion ? 0 : 7)
        .onAppear {
            withAnimation(reduceMotion ? nil : .timingCurve(0.19, 1, 0.22, 1, duration: 0.28)) {
                entered = true
            }
        }
    }

    private var dismiss: some View {
        Button(action: close) {
            Image(systemName: "xmark").font(.system(size: 12, weight: .semibold))
                .frame(width: 40, height: 40).contentShape(Rectangle())
        }
        .help("Dismiss tour").accessibilityLabel("Dismiss tour").keyboardShortcut(.cancelAction)
    }

    private var welcome: some View {
        VStack(spacing: 16) {
            Text("Welcome to ") + Text("Scubadive").italic().foregroundColor(mint)
            VStack(spacing: 7) {
                Text("Bring Live to your cursor with \(key.label).").font(.headline)
                Text(enabled ? "Try opening the text box. Your request stays here until you send it." :
                    "Shortcuts can override app keys. You can try this one for free. Sending starts a paid call with your API key and sharing settings.")
                    .foregroundStyle(.white.opacity(0.8)).font(.system(size: 14))
            }
            .fixedSize(horizontal: false, vertical: true)
            HStack(spacing: 10) {
                Button(action: setup) {
                    Text("Open setup").padding(.horizontal, 18).frame(height: 40)
                        .background(.white.opacity(0.12), in: Capsule())
                }
                Button(action: advance) {
                    Text(enabled ? "Try the shortcut" : "Enable shortcuts and try")
                        .foregroundStyle(ink).padding(.horizontal, 18).frame(height: 40)
                        .background(mint, in: Capsule())
                }
            }
            .font(.system(size: 14, weight: .semibold))
        }
        .font(.system(size: 38, weight: .medium, design: .serif))
        .multilineTextAlignment(.center)
        .padding(.horizontal, 30).padding(.top, 36).padding(.bottom, 21).frame(width: 514)
        .background(ink.opacity(0.94), in: RoundedRectangle(cornerRadius: 32, style: .continuous))
        .overlay(RoundedRectangle(cornerRadius: 32, style: .continuous).strokeBorder(.white.opacity(0.2)))
        .overlay(alignment: .topTrailing) { dismiss.padding(5) }
        .overlay(alignment: .top) { FloatingAvatar(size: 54, visible: true).offset(y: -26) }
        .padding(.top, 24)
    }

    private var practice: some View {
        HStack(alignment: .bottom, spacing: 10) {
            VStack(alignment: .trailing, spacing: 7) {
                HStack(spacing: 0) {
                    Text(conflict ? "That shortcut is in use. Change it in Settings → Shortcuts." :
                        "Click in a text box in another app, like Notes or Messages.")
                        .padding(.vertical, 12).padding(.leading, 16).fixedSize(horizontal: false, vertical: true)
                    dismiss
                }
                .background(ink.opacity(0.96), in: RoundedRectangle(cornerRadius: 21, style: .continuous))
                .overlay(RoundedRectangle(cornerRadius: 21, style: .continuous).strokeBorder(.white.opacity(0.22)))
                HStack(spacing: 7) {
                    if conflict {
                        Button("Open Settings", action: setup).frame(height: 40)
                    } else {
                        Text("Press")
                        Text(key.label).fontWeight(.semibold).lineLimit(1)
                            .padding(.horizontal, 9).padding(.vertical, 4)
                            .background(ink.opacity(0.08), in: RoundedRectangle(cornerRadius: 7))
                            .overlay(RoundedRectangle(cornerRadius: 7).strokeBorder(ink.opacity(0.38)))
                        Text("and type a request")
                    }
                }
                .foregroundStyle(ink)
                .padding(.horizontal, 16).frame(minHeight: 48)
                .background(mint, in: UnevenRoundedRectangle(topLeadingRadius: 21, bottomLeadingRadius: 21,
                                                             bottomTrailingRadius: 5, topTrailingRadius: 21))
            }.frame(width: 302)
            FloatingAvatar(size: 44, visible: true)
        }
        .font(.system(size: 15, weight: .medium, design: .rounded))
    }
}

/// Preflight checks only. Opening this view never starts a call or asks for access.
@MainActor struct SetupGuide: View {
    @ObservedObject var session: Session
    @ObservedObject var live: LiveSession
    var visible = true
    let onSettings: () -> Void
    let onPhone: () -> Void
    let onDone: () -> Void
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    private enum Step { case voice, desktop, phone }
    @State private var expanded: Step? = .voice
    @State private var microphone = AVCaptureDevice.authorizationStatus(for: .audio)
    @State private var screen = false
    @State private var control = false
    @State private var driver: String?
    @State private var skydive = false

    private func refresh() {
        microphone = AVCaptureDevice.authorizationStatus(for: .audio)
        screen = CGPreflightScreenCaptureAccess()
        control = AXIsProcessTrusted()
        driver = AudioDevices.preferredUID
        skydive = NSWorkspace.shared.urlForApplication(withBundleIdentifier: "com.openai.sky.dive") != nil
    }

    private let ocean = Color(red: 0.015, green: 0.065, blue: 0.12)
    private let aqua = Color(red: 0.41, green: 0.96, blue: 0.88)
    private let detail = Color(red: 0.76, green: 0.85, blue: 0.91)

    private var welcome: some View {
        VStack(spacing: 7) {
            FloatingAvatar(size: 58, visible: visible)
                .frame(width: 100, height: 69)
            Text("Welcome to Scubadive")
                .font(.system(size: 25, weight: .semibold, design: .rounded))
                .accessibilityAddTraits(.isHeader)
            Button { GettingStarted.shared.present(.welcome) } label: {
                Label("Try handoff at the cursor", systemImage: "text.cursor")
                    .font(.system(size: 14, weight: .semibold)).foregroundStyle(aqua)
                    .padding(.horizontal, 14).frame(height: 40)
                    .background(aqua.opacity(0.12), in: Capsule())
            }
            .buttonStyle(.plain).disabled(live.phase != .idle || session.dryRun)
            Text("Choose what to share. Pair a phone anytime.")
                .font(.system(size: 14)).foregroundStyle(detail)
        }
        .multilineTextAlignment(.center)
        .padding(.horizontal, 22).padding(.top, 12).padding(.bottom, 14)
        .frame(maxWidth: .infinity)
    }

    var body: some View {
        VStack(spacing: 0) {
            ScrollView {
                VStack(spacing: 0) {
                    welcome
                    VStack(spacing: 10) {
                        section(.voice, "waveform", "Talk on this Mac",
                                live.phase == .talking ? "Live now" : "Start here") { voice }
                        section(.desktop, "display", "Show your screen",
                                screen && control ? "Access granted" : "Optional") { desktop }
                        section(.phone, "iphone", "Connect your phone",
                                session.online ? "Connected" : session.trusted ? "Paired" : "Optional") { phone }
                    }
                    .frame(maxWidth: 620)
                    .padding(.horizontal, 26).padding(.bottom, 16)
                }
            }
            .scrollBounceBehavior(.basedOnSize)
            HStack {
                Button { refresh() } label: { Label("Check again", systemImage: "arrow.clockwise") }
                    .buttonStyle(.plain).foregroundStyle(detail)
                Spacer()
                Button("Done", action: onDone)
                    .keyboardShortcut(.cancelAction).buttonStyle(.plain)
                    .padding(.horizontal, 17).padding(.vertical, 7)
                    .background(.white.opacity(0.09), in: Capsule())
            }
            .frame(maxWidth: 620)
            .padding(.horizontal, 24).padding(.vertical, 8)
        }
        .font(.system(size: 14)).foregroundStyle(.white).tint(aqua)
        .padding(.vertical, 14)
        .environment(\.colorScheme, .dark)
        .onAppear { refresh() }
        .onReceive(NotificationCenter.default.publisher(for: NSWindow.didBecomeKeyNotification)) { _ in refresh() }
    }

    private func section<Content: View>(_ step: Step, _ symbol: String, _ title: String, _ tag: String,
                                        @ViewBuilder content: () -> Content) -> some View {
        let open = expanded == step
        return VStack(alignment: .leading, spacing: 9) {
            Button {
                withAnimation(reduceMotion ? nil : .easeInOut(duration: 0.18)) {
                    expanded = open ? nil : step
                }
            } label: {
                HStack(spacing: 10) {
                    Image(systemName: symbol).font(.system(size: 16, weight: .medium))
                        .foregroundStyle(aqua).frame(width: 32, height: 32)
                        .background(aqua.opacity(0.1), in: Circle())
                    Text(title).font(.system(size: 15, weight: .semibold))
                    Spacer()
                    Text(tag).font(.system(size: 12, weight: .medium)).foregroundStyle(tag == "Optional" ? detail : aqua)
                    Image(systemName: "chevron.right").font(.caption.bold())
                        .foregroundStyle(detail).rotationEffect(.degrees(open ? 90 : 0))
                }
                .contentShape(Rectangle())
            }
            .buttonStyle(.plain)
            .accessibilityValue(open ? "Expanded" : "Collapsed")
            if open {
                Divider()
                content().fixedSize(horizontal: false, vertical: true)
            }
        }
        .padding(.horizontal, 17).padding(.vertical, open ? 12 : 9)
        .oceanGlass(18)
        .overlay(RoundedRectangle(cornerRadius: 18, style: .continuous)
            .strokeBorder(open ? aqua.opacity(0.38) : .white.opacity(0.12)))
    }

    private var voice: some View {
        VStack(alignment: .leading, spacing: 12) {
            Text("In Settings, save an OpenAI API key with GPT-Live access in Keychain. Live reuses it on this Mac.")
            check("Microphone", microphone == .authorized,
                  microphone == .notDetermined ? "Asked when you start" : "Check access")
            if microphone == .denied || microphone == .restricted {
                settings("Microphone settings", pane: "Microphone")
            }
            Text("Live shares your voice and, by default, your primary screen with OpenAI. Turn off screen sharing for voice only. Your project pays for usage. History saves transcripts on this Mac unless you turn it off.")
                .foregroundStyle(detail)
            destination("Open Settings", symbol: "gearshape", action: onSettings)
        }
    }

    private var desktop: some View {
        VStack(alignment: .leading, spacing: 12) {
            Text("The Live page remembers your screen sharing choice. OpenAI receives video and snapshots of your primary display. Hide private content first.")
            check("Screen Recording", screen, "Access needed")
            if !screen { settings("Screen Recording settings", pane: "ScreenCapture") }
            check(ControlPermission.pane(), control, "Access needed")
            if !control {
                Button("Open control settings…") { session.openControlSettings() }
            }
            Text("Choose when to review clicks and keystrokes in Settings. If macOS asks you to reopen Scubadive, quit it first.")
                .foregroundStyle(detail)
            destination("Open Settings", symbol: "gearshape", action: onSettings)
        }
    }

    private func destination(_ title: String, symbol: String, action: @escaping () -> Void) -> some View {
        Button(action: action) {
            Label(title, systemImage: symbol)
                .font(.system(size: 14, weight: .semibold)).foregroundStyle(ocean)
                .frame(maxWidth: .infinity).padding(.vertical, 10)
                .background(aqua, in: Capsule())
        }
        .buttonStyle(.plain)
    }

    private var phone: some View {
        VStack(alignment: .leading, spacing: 12) {
            destination("Open Phone", symbol: "iphone", action: onPhone)
            Text("Get Scubadive on your phone").font(.headline)
            Text("Use scubadive.dev/pair in your phone browser, or download the source and build the iPhone app in Xcode. The iPhone app isn’t on the App Store yet.")
            HStack {
                Link("Download source ↗", destination: URL(string: "https://github.com/HamedMP/scubadive/archive/refs/heads/main.zip")!)
                Link("iPhone build guide ↗", destination: URL(string: "https://github.com/HamedMP/scubadive/tree/main/ios")!)
            }
            Text("Allow Camera to scan, or enter the code instead. Allow Microphone when you want to speak. Allow Local Network if prompted for a direct connection.")
                .foregroundStyle(detail)
            Divider()
            Text("For a quick test, open browser pairing on this Mac and scan the QR with your phone camera. Audio plays through the Mac’s speakers or headphones.")
            Link("Open browser pairing ↗", destination: URL(string: "https://scubadive.dev/pair")!)
            Divider()
            Text("Use your phone as a Mac microphone").font(.headline)
            check(driver == AudioDevices.blackHole ? "BlackHole 2ch" : "Scubadive Mic", driver != nil, "Driver needed")
            if driver == nil {
                Text("Install Scubadive Mic or BlackHole 2ch before pairing through the menu.")
                HStack {
                    Link("Driver guide ↗", destination: URL(string: "https://github.com/HamedMP/scubadive/tree/main/mac/Driver")!)
                    Link("BlackHole ↗", destination: URL(string: "https://existential.audio/blackhole/")!)
                }
            }
            Text("Open Phone to pair using WebRTC. Choose Show pairing QR. Scan it on your phone and enter the six digits on your Mac. Select the virtual mic in the app you want to use.")
            Text(skydive
                 ? "For Skydive, enable Control Skydive’s microphone before pairing. This allows phone control of Skydive and the Mac input."
                 : "Skydive is optional. Leave Control Skydive’s microphone off for other apps.")
                .foregroundStyle(detail)
            Divider()
            Text("For iPhone Live, remember your phone over WebRTC, save your API key, then enable Live control from trusted phone in Settings. Your project pays for calls. Start from your iPhone with this Mac unlocked.")
            Text("Disconnect keeps your pairing. Unpair removes access.").foregroundStyle(detail)
        }
    }

    private func check(_ title: String, _ allowed: Bool, _ pending: String) -> some View {
        HStack {
            Image(systemName: allowed ? "checkmark.circle.fill" : "circle")
                .foregroundStyle(allowed ? aqua : detail)
            Text(title).fontWeight(.medium)
            Spacer()
            Text(allowed ? "Ready" : pending).font(.callout).foregroundStyle(allowed ? aqua : detail)
        }
        .padding(.vertical, 9).padding(.horizontal, 11)
        .background(ocean.opacity(0.55), in: RoundedRectangle(cornerRadius: 10))
    }

    private func settings(_ title: String, pane: String) -> some View {
        Button(title + "…") {
            if let url = URL(string: "x-apple.systempreferences:com.apple.preference.security?Privacy_" + pane) {
                NSWorkspace.shared.open(url)
            }
        }
    }
}
