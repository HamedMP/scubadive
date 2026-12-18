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
            let panel = NSPanel(contentRect: NSRect(x: 0, y: 0, width: 540, height: 610),
                                styleMask: [.titled, .closable, .resizable, .nonactivatingPanel],
                                backing: .buffered, defer: false)
            panel.title = "Getting started with Scubadive"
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

    var body: some View {
        VStack(spacing: 0) {
            HStack(spacing: 14) {
                Image(nsImage: NSApp.applicationIconImage)
                    .resizable().frame(width: 68, height: 68).accessibilityHidden(true)
                VStack(alignment: .leading, spacing: 4) {
                    Text("Welcome to Scubadive").font(.title.bold())
                    Text("Start with your voice. Add a screen or phone anytime.")
                        .foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
                }
                Spacer(minLength: 0)
            }
            .padding(22)
            .background(LinearGradient(colors: [.cyan.opacity(0.18), .mint.opacity(0.05)],
                                       startPoint: .topLeading, endPoint: .bottomTrailing))
            Divider()
            ScrollView {
                VStack(spacing: 12) {
                    section(.voice, "waveform", "Talk on this Mac",
                            live.phase == .talking ? "Live now" : "Start here") { voice }
                    section(.desktop, "display", "Show your screen",
                            screen && control ? "Access granted" : "Optional") { desktop }
                    section(.phone, "iphone", "Connect your phone",
                            session.online ? "Connected" : session.trusted ? "Paired" : "Optional") { phone }
                }
                .padding(20)
            }
            Divider()
            HStack {
                Button { refresh() } label: { Label("Check again", systemImage: "arrow.clockwise") }
                    .buttonStyle(.plain)
                Spacer()
                Button("Done") { GettingStarted.shared.close() }.keyboardShortcut(.cancelAction)
            }
            .padding(.horizontal, 22).padding(.vertical, 14)
        }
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
                    Image(systemName: symbol).font(.title3).foregroundStyle(.teal).frame(width: 24)
                    Text(title).font(.headline)
                    Spacer()
                    Text(tag).font(.callout).foregroundStyle(.secondary)
                    Image(systemName: "chevron.right").font(.caption.bold())
                        .foregroundStyle(.secondary).rotationEffect(.degrees(open ? 90 : 0))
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
        .padding(16)
        .background(.background, in: RoundedRectangle(cornerRadius: 14))
        .overlay(RoundedRectangle(cornerRadius: 14).strokeBorder(.primary.opacity(0.1)))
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
                .foregroundStyle(.secondary)
            Button {
                GettingStarted.shared.close()
                LivePanel.shared.show()
            } label: {
                Label("Open Scubadive Live", systemImage: "waveform").frame(maxWidth: .infinity)
            }
            .controlSize(.large).buttonStyle(.borderedProminent).disabled(live.phase != .idle)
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
                .foregroundStyle(.secondary)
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
                .foregroundStyle(.secondary)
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
                .foregroundStyle(.secondary)
            Divider()
            Text("For iPhone Live, pair the app over WebRTC. Keep the phone mic muted, choose Allow one phone call in Live on your Mac, then start Live on your iPhone. The API key stays on your Mac.")
            Text("Disconnect keeps your pairing. Unpair removes access.").foregroundStyle(.secondary)
        }
    }

    private func check(_ title: String, _ allowed: Bool, _ pending: String) -> some View {
        HStack {
            Image(systemName: allowed ? "checkmark.circle.fill" : "circle")
                .foregroundStyle(allowed ? Color.green : Color.secondary)
            Text(title).fontWeight(.medium)
            Spacer()
            Text(allowed ? "Ready" : pending).font(.callout).foregroundStyle(.secondary)
        }
    }

    private func settings(_ title: String, pane: String) -> some View {
        Button(title + "…") {
            if let url = URL(string: "x-apple.systempreferences:com.apple.preference.security?Privacy_" + pane) {
                NSWorkspace.shared.open(url)
            }
        }
    }
}
