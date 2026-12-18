import AppKit
import AVFoundation
import SwiftUI

/// Opened explicitly from the dive mask menu. This window never starts a
/// session, reads credentials or requests access on appearance.
@MainActor final class GettingStarted: NSObject, NSWindowDelegate {
    static let shared = GettingStarted()
    private var window: NSPanel?

    func show() {
        if window == nil {
            let panel = NSPanel(contentRect: NSRect(x: 0, y: 0, width: 580, height: 740),
                                styleMask: [.titled, .closable, .resizable, .nonactivatingPanel, .fullSizeContentView],
                                backing: .buffered, defer: false)
            panel.title = "Getting started with Scubadive"
            panel.titlebarAppearsTransparent = true
            panel.titleVisibility = .hidden
            panel.appearance = NSAppearance(named: .darkAqua)
            panel.backgroundColor = NSColor(red: 0.015, green: 0.065, blue: 0.12, alpha: 1)
            panel.hidesOnDeactivate = false
            panel.isReleasedWhenClosed = false
            panel.delegate = self
            let host = NSHostingView(rootView: SetupGuide(session: .shared, live: .shared))
            host.sizingOptions = []
            panel.contentView = host
            panel.contentMinSize = NSSize(width: 440, height: 390)
            panel.center()
            window = panel
        }
        window?.makeKeyAndOrderFront(nil)
    }

    func close() { window?.close() }

    func windowWillClose(_ notification: Notification) {
        window = nil
    }
}

@MainActor private struct SetupGuide: View {
    @ObservedObject var session: Session
    @ObservedObject var live: LiveSession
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
    @State private var entered = Date()

    // Cut off the baked-in social preview text before scaling, even when
    // someone resizes the window to a very tall or narrow aspect ratio.
    private static let surface: NSImage? = {
        guard let url = Bundle.main.url(forResource: "underwater-v1", withExtension: "jpg"),
              let image = NSImage(contentsOf: url),
              let pixels = image.cgImage(forProposedRect: nil, context: nil, hints: nil),
              let crop = pixels.cropping(to: CGRect(x: 0, y: 0, width: CGFloat(pixels.width),
                                                    height: CGFloat(pixels.height * 42 / 100))) else { return nil }
        return NSImage(cgImage: crop, size: NSSize(width: CGFloat(crop.width), height: CGFloat(crop.height)))
    }()

    private var welcome: some View {
        VStack(spacing: 7) {
            TimelineView(.animation(minimumInterval: 1.0 / 24, paused: reduceMotion)) { tick in
                let age = max(0, tick.date.timeIntervalSince(entered))
                WaterBadge(phase: reduceMotion ? 0.35 : (age / 5).truncatingRemainder(dividingBy: 1),
                           pop: reduceMotion ? 1 : min(1, age / 0.65), speaking: false)
                    .scaleEffect(1.34)
                    .shadow(color: ocean.opacity(0.55), radius: 16, y: 5)
                    .offset(y: reduceMotion ? 0 : sin(age * 1.6) * 2)
            }
            .frame(width: 128, height: 98)
            .accessibilityHidden(true)
            Text("Welcome to Scubadive")
                .font(.system(size: 31, weight: .semibold, design: .rounded))
                .accessibilityAddTraits(.isHeader)
            Text("Start with your voice. Add a screen or phone anytime.")
                .font(.system(size: 14)).foregroundStyle(detail)
        }
        .multilineTextAlignment(.center)
        .padding(.horizontal, 22).padding(.top, 44).padding(.bottom, 24)
        .frame(maxWidth: .infinity)
        .background(alignment: .top) {
            ZStack {
                LinearGradient(colors: [.cyan.opacity(0.42), ocean], startPoint: .top, endPoint: .bottom)
                if let surface = Self.surface {
                    GeometryReader { area in
                        Image(nsImage: surface).resizable().scaledToFill()
                            .frame(width: area.size.width, height: area.size.height, alignment: .top)
                            .clipped()
                    }
                }
                LinearGradient(stops: [
                    .init(color: ocean.opacity(0.15), location: 0),
                    .init(color: ocean.opacity(0.34), location: 0.34),
                    .init(color: ocean.opacity(0.93), location: 0.72),
                    .init(color: ocean, location: 1)
                ], startPoint: .top, endPoint: .bottom)
            }
            .frame(height: 228).clipped().accessibilityHidden(true)
        }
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
            .ignoresSafeArea(.container, edges: .top)
            HStack {
                Button { refresh() } label: { Label("Check again", systemImage: "arrow.clockwise") }
                    .buttonStyle(.plain).foregroundStyle(detail)
                Spacer()
                Button("Done") { GettingStarted.shared.close() }
                    .keyboardShortcut(.cancelAction).buttonStyle(.plain)
                    .padding(.horizontal, 17).padding(.vertical, 7)
                    .background(.white.opacity(0.09), in: Capsule())
            }
            .frame(maxWidth: 620)
            .padding(.horizontal, 28).padding(.vertical, 14)
        }
        .font(.system(size: 14)).foregroundStyle(.white).tint(aqua)
        .background(ocean.ignoresSafeArea())
        .environment(\.colorScheme, .dark)
        .onAppear { refresh() }
        .onReceive(NotificationCenter.default.publisher(for: NSWindow.didBecomeKeyNotification)) { _ in refresh() }
    }

    private func section<Content: View>(_ step: Step, _ symbol: String, _ title: String, _ tag: String,
                                        @ViewBuilder content: () -> Content) -> some View {
        let open = expanded == step
        return VStack(alignment: .leading, spacing: 14) {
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
        .padding(.horizontal, 17).padding(.vertical, open ? 16 : 12)
        .background(open ? Color(red: 0.035, green: 0.15, blue: 0.215) : Color.white.opacity(0.055),
                    in: RoundedRectangle(cornerRadius: 18, style: .continuous))
        .overlay(RoundedRectangle(cornerRadius: 18, style: .continuous)
            .strokeBorder(open ? aqua.opacity(0.38) : .white.opacity(0.12)))
    }

    private var voice: some View {
        VStack(alignment: .leading, spacing: 12) {
            Text("Open Live and enter an OpenAI API key with GPT-Live access, or use one saved in Keychain. Saving is optional.")
            check("Microphone", microphone == .authorized,
                  microphone == .notDetermined ? "Asked when you start" : "Check access")
            if microphone == .denied || microphone == .restricted {
                settings("Microphone settings", pane: "Microphone")
            }
            Text("Choose Start Live to send your voice to OpenAI. Your project pays for the session and delegated work. Muting keeps it running. The square button ends the call.")
                .foregroundStyle(detail)
            Button {
                GettingStarted.shared.close()
                LivePanel.shared.show()
            } label: {
                Label("Open Scubadive Live", systemImage: "waveform")
                    .font(.system(size: 15, weight: .semibold)).foregroundStyle(ocean)
                    .frame(maxWidth: .infinity).padding(.vertical, 12)
                    .background(aqua, in: Capsule())
            }
            .buttonStyle(.plain).disabled(live.phase != .idle)
        }
    }

    private var desktop: some View {
        VStack(alignment: .leading, spacing: 12) {
            Text("In Live, choose Share primary screen and allow actions. OpenAI receives video and snapshots of your primary display. Hide private content first.")
            check("Screen Recording", screen, "Access needed")
            if !screen { settings("Screen Recording settings", pane: "ScreenCapture") }
            check(ControlPermission.pane(), control, "Access needed")
            if !control {
                Button("Open control settings…") { session.openControlSettings() }
            }
            Text("Review each batch of clicks or keystrokes before it runs. If macOS asks you to reopen Scubadive, quit from the dive mask menu first.")
                .foregroundStyle(detail)
        }
    }

    private var phone: some View {
        VStack(alignment: .leading, spacing: 12) {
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
            Text("In the dive mask menu, choose WebRTC → Show pairing QR. Scan it on your phone and enter the six digits on your Mac. Select the virtual mic in the app you want to use.")
            Text(skydive
                 ? "For Skydive, enable Control Skydive’s microphone before pairing. This allows phone control of Skydive and the Mac input."
                 : "Skydive is optional. Leave Control Skydive’s microphone off for other apps.")
                .foregroundStyle(detail)
            Divider()
            Text("For iPhone Live, pair the app over WebRTC. Keep the phone mic muted, choose Allow one phone call in Live on your Mac, then start Live on your iPhone. The API key stays on your Mac.")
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
