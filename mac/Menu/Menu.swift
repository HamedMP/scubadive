import SwiftUI

// Use the same mask outline as the favicon, drawn at menu bar scale.
// Template images follow macOS tint changes and selection highlighting.
enum DiveMask {
    static let idle = make(paired: false)
    static let paired = make(paired: true)

    private static func make(paired: Bool) -> NSImage {
        // Keep the status item stationary while the menu is open.
        let size = NSSize(width: 24, height: 18)
        let image = NSImage(size: size, flipped: true) { _ in
            func point(_ x: CGFloat, _ y: CGFloat) -> NSPoint {
                NSPoint(x: 11 + (x - 32) * 0.36, y: 9.5 + (y - 32) * 0.36)
            }
            let mask = NSBezierPath()
            mask.move(to: point(7, 34))
            mask.curve(to: point(28, 16), controlPoint1: point(7, 19), controlPoint2: point(14, 16))
            mask.line(to: point(36, 16))
            mask.curve(to: point(57, 34), controlPoint1: point(50, 16), controlPoint2: point(57, 19))
            mask.curve(to: point(43, 48), controlPoint1: point(57, 42), controlPoint2: point(52, 48))
            mask.curve(to: point(32, 40), controlPoint1: point(37, 48), controlPoint2: point(37, 40))
            mask.curve(to: point(21, 48), controlPoint1: point(27, 40), controlPoint2: point(27, 48))
            mask.curve(to: point(7, 34), controlPoint1: point(12, 48), controlPoint2: point(7, 42))
            mask.close()
            mask.lineWidth = 1.75
            mask.lineJoinStyle = .round
            NSColor.black.set()
            mask.stroke()
            if paired {
                mask.fill()
                NSBezierPath(ovalIn: NSRect(x: 20.5, y: 4, width: 3, height: 3)).fill()
                NSBezierPath(ovalIn: NSRect(x: 18, y: 0.5, width: 2, height: 2)).fill()
            }

            // Cut the reflection out of the solid silhouette so it remains
            // visible under every menu bar tint, including selection.
            let reflection = NSBezierPath()
            reflection.move(to: point(17, 30))
            reflection.curve(to: point(24, 24), controlPoint1: point(17, 26), controlPoint2: point(20, 24))
            reflection.lineWidth = 1.75
            reflection.lineCapStyle = .round
            if let context = NSGraphicsContext.current?.cgContext {
                context.saveGState()
                if paired { context.setBlendMode(.clear) }
                reflection.stroke()
                context.restoreGState()
            }
            return true
        }
        image.isTemplate = true
        image.accessibilityDescription = paired ? "Phone paired" : "No phone paired"
        return image
    }
}

@MainActor final class Delegate: NSObject, NSApplicationDelegate {
    func applicationDidFinishLaunching(_ notification: Notification) {
        // Launch with open -n -W --args --check-setup so permissions are
        // evaluated under the app identity, independently of a terminal.
        if CommandLine.arguments.contains("--check-setup") {
            guard let directory = Bundle.main.executableURL?.deletingLastPathComponent() else { exit(1) }
            let check = Process()
            check.executableURL = directory.appendingPathComponent("ScubadiveBridge")
            check.arguments = ["--check"]
            do { try check.run() } catch { exit(1) }
            check.waitUntilExit()
            exit(check.terminationStatus)
        }
        let center = NSWorkspace.shared.notificationCenter
        for name in [NSWorkspace.willSleepNotification, NSWorkspace.sessionDidResignActiveNotification] {
            center.addObserver(self, selector: #selector(suspendDesktop), name: name, object: nil)
        }
        for name in [NSWorkspace.didWakeNotification, NSWorkspace.sessionDidBecomeActiveNotification] {
            center.addObserver(self, selector: #selector(resumeDesktop), name: name, object: nil)
        }
        let distributed = DistributedNotificationCenter.default()
        distributed.addObserver(self, selector: #selector(suspendDesktop),
                                name: .init("com.apple.screenIsLocked"), object: nil)
        distributed.addObserver(self, selector: #selector(resumeDesktop),
                                name: .init("com.apple.screenIsUnlocked"), object: nil)
        Session.shared.resumeDesktop()
        if !Session.shared.dryRun && !CommandLine.arguments.contains("--background") {
            ScubadiveHome.shared.show()
        }
    }

    // Finder, Spotlight and Launchpad send a reopen event when the menu
    // helper is already running. A status item alone is not a visible Home.
    func applicationShouldHandleReopen(_ sender: NSApplication, hasVisibleWindows flag: Bool) -> Bool {
        guard !Session.shared.dryRun else { return false }
        if LiveSession.shared.phase == .idle {
            ScubadiveHome.shared.show()
        } else {
            LivePanel.shared.show()
        }
        return false
    }

    @objc private func suspendDesktop(_ note: Notification) { LivePanel.shared.dismiss(); LiveWorkspace.shared.clear(); Session.shared.suspendDesktop() }
    @objc private func resumeDesktop(_ note: Notification) { Session.shared.resumeDesktop() }

    func applicationShouldTerminate(_ sender: NSApplication) -> NSApplication.TerminateReply {
        LivePanel.shared.dismiss()
        return Session.shared.quit()
    }
}

@main @MainActor
struct MenuApp: App {
    @NSApplicationDelegateAdaptor(Delegate.self) private var delegate
    @StateObject private var session = Session.shared

    @StateObject private var live = LiveSession.shared

    var body: some Scene {
        let paired = session.online || live.phase != .idle
        MenuBarExtra {
            ControlPanel(session: session, live: live)
        } label: {
            Image(nsImage: paired ? DiveMask.paired : DiveMask.idle)
                .renderingMode(.template)
                .accessibilityLabel(live.phase != .idle ? "Scubadive Live" : paired ? "Scubadive, phone paired" :
                    session.disconnected ? "Scubadive, disconnected" : "Scubadive, waiting for phone")
        }
        .menuBarExtraStyle(.window)
    }
}

@MainActor private struct ControlPanel: View {
    @ObservedObject var session: Session
    @ObservedObject var live: LiveSession
    @FocusState private var entering: Bool

    var body: some View {
        VStack(alignment: .leading, spacing: 14) {
            HStack {
                Image(nsImage: session.online ? DiveMask.paired : DiveMask.idle)
                    .renderingMode(.template)
                    .foregroundStyle(.cyan)
                    .accessibilityHidden(true)
                Text("Scubadive").font(.title3.bold())
                Spacer()
                if session.dryRun {
                    Text("Self-test").foregroundStyle(.secondary)
                } else {
                    Button { ScubadiveHome.shared.show() } label: {
                        Label("Home", systemImage: "house").labelStyle(.titleOnly)
                    }
                    .buttonStyle(.link)
                    Button { GettingStarted.shared.show() } label: {
                        Label("Getting started", systemImage: "questionmark.circle")
                    }
                    .buttonStyle(.link)
                }
            }
            if !session.dryRun {
                HStack {
                    Button { LivePanel.shared.show() } label: {
                        Label(live.phase == .idle ? "Scubadive Live" : "Show Live", systemImage: "waveform")
                    }
                    .buttonStyle(.borderedProminent)
                    Button { LiveWorkspace.shared.show() } label: {
                        Label("Canvas", systemImage: "pencil.and.scribble")
                    }
                    if live.phase != .idle {
                        Button("End Live", role: .destructive) { live.stop() }
                    }
                }
                if live.phase == .talking && live.allowBrowsing {
                    Button("Show workspace browser") { LiveWorkspace.shared.showBrowser() }
                }
                if live.phase == .idle { Text("Talk directly to GPT-Live or pair a phone below.").font(.caption) }
            }
            Divider()
            content
            if !session.message.isEmpty {
                Text(session.message).font(.callout).fixedSize(horizontal: false, vertical: true)
            }
            if session.busy && !session.dryRun {
                if session.screen && session.phase != .paired {
                    Label("Primary screen enabled", systemImage: "display").foregroundStyle(.orange)
                }
                Text("Other apps using your Mac input may hear phone audio while the mic is on.")
                    .font(.caption).foregroundStyle(.secondary)
            }
            if !session.dryRun && (session.phase == .paired || session.phase == .idle) {
                if session.accessNeeded {
                    Text(ControlPermission.guidance).font(.callout)
                        .fixedSize(horizontal: false, vertical: true)
                    Button("Open Privacy Settings…") { session.openControlSettings() }
                        .buttonStyle(.borderedProminent)
                }
                InputMenu(session: session)
                HStack(spacing: 10) {
                    Button(session.paused && session.phase == .paired ? "Resume phone audio" : "Restore Mac audio") {
                        session.audioButton()
                    }
                    .disabled(session.changingAudio)
                    Button("Sound settings…") {
                        NSWorkspace.shared.open(URL(string: "x-apple.systempreferences:com.apple.Sound-Settings.extension")!)
                    }.buttonStyle(.link)
                }
                if !session.audioNotice.isEmpty {
                    Text(session.audioNotice).font(.callout).fixedSize(horizontal: false, vertical: true)
                }
            }
            if session.trusted || session.storageError || session.phase == .paired {
                HStack(spacing: 10) {
                    if session.trusted && !session.storageError && session.phase != .stopping {
                        if session.disconnected {
                            Button("Reconnect") { session.reconnect() }
                                .buttonStyle(.borderedProminent)
                                .disabled(session.changingAudio)
                        } else {
                            Button("Disconnect") { session.disconnect() }
                        }
                    }
                    Button("Unpair phone", role: .destructive) { session.unpair() }
                }
            } else if session.busy {
                Button("Cancel", role: .destructive) { session.stop() }.disabled(session.phase == .stopping)
            }
            Divider()
            Button("Quit Scubadive") { NSApp.terminate(nil) }
                .keyboardShortcut("q")
                .buttonStyle(.plain)
        }
        .padding(18)
        .frame(width: 336, alignment: .leading)
        .fixedSize(horizontal: false, vertical: true)
    }

    @ViewBuilder private var content: some View {
        switch session.phase {
        case .idle:
            if session.storageError {
                Button("Retry Keychain") { session.resumeDesktop() }
            } else if session.disconnected {
                Label("Phone disconnected", systemImage: "iphone").font(.headline)
                Text("Your phone stays paired. Reconnect here to allow access again.")
            } else if session.trusted {
                Button("Reconnect now") { session.reconnect() }.disabled(session.changingAudio)
            } else {
                if session.dryRun {
                    Text("Test the embedded WebRTC connection. The Mac won’t route audio or share its display. Leave the phone mic off.")
                } else {
                    Toggle("Control Skydive’s microphone", isOn: $session.skydive)
                    if session.skydive {
                        Text("Your phone can open and quit Skydive and switch the Mac input. Turning on the phone mic can take over an active voice session.")
                    } else {
                        Text("Select Scubadive Mic (or BlackHole 2ch) in the app where you want to hear your phone. The Mac’s default input stays unchanged.")
                    }
                    Picker("Connection", selection: $session.tailnet) {
                        Text("WebRTC").tag(false)
                        Text("Tailscale").tag(true)
                    }
                    .pickerStyle(.segmented)
                    .labelsHidden()
                    Toggle("Remember this phone in Keychain", isOn: $session.remember)
                    Toggle("Share entire primary screen", isOn: $session.screen)
                    Text("Other apps using your Mac input may hear phone audio.")
                        .font(.caption).foregroundStyle(.secondary)
                }
                Button(session.dryRun ? "Start self-test" : "Show pairing QR") { session.start() }
                    .buttonStyle(.borderedProminent)
                    .controlSize(.large)
                    .disabled(session.changingAudio)
            }
        case .checking:
            ProgressView("Checking permissions…").controlSize(.small)
        case .waiting:
            ProgressView("Preparing connection…").controlSize(.small)
        case .scan:
            Text("Scan with your phone").font(.headline)
            if let qr = session.qr {
                Image(nsImage: qr).interpolation(.none).resizable().aspectRatio(contentMode: .fit)
                    .frame(width: 206, height: 206)
                    .padding(20)
                    .background(.white, in: RoundedRectangle(cornerRadius: 16))
                    .accessibilityLabel("Private Scubadive invitation")
                    .frame(maxWidth: .infinity)
            }
            if !session.invitation.isEmpty {
                Button { session.copyInvitation() } label: {
                    HStack(spacing: 8) {
                        Text(session.manualCode).font(.system(size: 13, weight: .medium, design: .monospaced))
                        Image(systemName: session.copied ? "checkmark" : "doc.on.doc")
                    }
                    .frame(maxWidth: .infinity, minHeight: 28)
                }
                .help(session.copied ? "Copied" : "Copy private pairing code")
            }
            Text("Keep this invitation private. It expires in two minutes.")
                .font(.callout).foregroundStyle(.secondary)
        case .approve:
            Text("Confirm your phone").font(.headline)
            Text("Enter the six digits on your phone within one minute.")
            TextField("000000", text: $session.code)
                .font(.title.monospacedDigit())
                .multilineTextAlignment(.center)
                .textFieldStyle(.roundedBorder)
                .focused($entering)
                .onAppear { entering = true }
                .onSubmit { session.approve() }
            Button("Approve connection") { session.approve() }
                .buttonStyle(.borderedProminent)
                .disabled(!session.validCode)
        case .confirming:
            ProgressView("Confirming phone…").controlSize(.small)
        case .paired:
            Label(session.online ? "Phone connected" : "Waiting for phone", systemImage: session.online ? "checkmark.circle.fill" : "iphone")
                .foregroundStyle(session.online ? Color.green : Color.secondary).font(.headline)
            if !session.dryRun {
                Text(session.paused ? "Phone audio paused" : session.skydive ? "Skydive via " + session.microphone : "Voice to " + session.microphone)
                Divider()
                if session.recordingDuration > 0 {
                    HStack {
                        Button { session.playRecording() } label: {
                            Label("Play recording", systemImage: "play.fill")
                        }
                        Text(String(format: "%.1f s", session.recordingDuration)).foregroundStyle(.secondary)
                        Spacer()
                        Button("Delete") { session.deleteRecording() }
                    }
                    Text("Voice test · Deleted after 5 minutes or on disconnect.")
                        .font(.caption).foregroundStyle(.secondary)
                    Divider()
                }
                Label(session.screen ? "Sharing the entire primary screen" : "Screen sharing is off",
                      systemImage: "display")
                    .foregroundStyle(session.screen ? Color.orange : Color.secondary)
                Button {
                    session.toggleScreen()
                } label: {
                    if session.changingScreen {
                        ProgressView(session.screen ? "Stopping…" : "Checking access…")
                            .controlSize(.small)
                    } else {
                        Label(session.screen ? "Stop sharing" : "Share primary screen",
                              systemImage: session.screen ? "stop.circle" : "rectangle.on.rectangle")
                    }
                }
                .buttonStyle(.borderedProminent)
                .disabled(session.changingScreen)
                if !session.screenError.isEmpty {
                    Text(session.screenError).font(.callout).fixedSize(horizontal: false, vertical: true)
                }
                Divider()
                if session.skydive, let app = NSWorkspace.shared.urlForApplication(withBundleIdentifier: "com.openai.sky.dive") {
                    Button("Open Skydive") { NSWorkspace.shared.open(app) }
                }
            }
            Text(session.dryRun ? "Test connection established. End the session when finished." :
                session.trusted ? "Phone remembered. Unpair to revoke access." : "This connection ends when you quit Scubadive.")
        case .stopping:
            ProgressView("Ending session…").controlSize(.small)
        }
    }
}

@MainActor private struct InputMenu: View {
    @ObservedObject var session: Session
    @State private var choices: [AudioDevices.Input] = []
    @State private var current: String?

    var body: some View {
        Picker("Mac input", selection: Binding(
            get: { current },
            set: { if let uid = $0 { session.chooseInput(uid) } }
        )) {
            if current == nil { Text("Unavailable").tag(nil as String?) }
            ForEach(choices) { device in
                Text(device.name).tag(Optional(device.id))
            }
        }
        .disabled(session.changingAudio)
        .help("Switching the system input mutes phone audio. Tap the phone mic to switch automatically.")
        .task(id: session.changingAudio) {
            // Refresh only while the menu is visible, including changes in Sound settings.
            repeat {
                session.checkControlAccess()
                choices = AudioDevices.inputs
                current = AudioDevices.currentInput
                do { try await Task.sleep(for: .seconds(1)) } catch { return }
            } while !Task.isCancelled
        }
    }
}
