import SwiftUI

// Use the same mask outline as the favicon, drawn at menu bar scale.
// Template images follow macOS tint changes and selection highlighting.
private enum DiveMask {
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
    func applicationShouldTerminate(_ sender: NSApplication) -> NSApplication.TerminateReply {
        Session.shared.quit()
    }
}

@main @MainActor
struct MenuApp: App {
    @NSApplicationDelegateAdaptor(Delegate.self) private var delegate
    @StateObject private var session = Session.shared

    var body: some Scene {
        let paired = session.phase == .paired
        MenuBarExtra {
            ControlPanel(session: session)
        } label: {
            Image(nsImage: paired ? DiveMask.paired : DiveMask.idle)
                .renderingMode(.template)
                .accessibilityLabel(paired ? "Scubadive, phone paired" : "Scubadive, no phone paired")
        }
        .menuBarExtraStyle(.window)
    }
}

@MainActor private struct ControlPanel: View {
    @ObservedObject var session: Session
    @FocusState private var entering: Bool

    var body: some View {
        VStack(alignment: .leading, spacing: 14) {
            HStack {
                Image(nsImage: session.phase == .paired ? DiveMask.paired : DiveMask.idle)
                    .renderingMode(.template)
                    .foregroundStyle(.cyan)
                    .accessibilityHidden(true)
                Text("Scubadive").font(.title3.bold())
                Spacer()
                if session.dryRun { Text("Self-test").foregroundStyle(.secondary) }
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
            if session.busy {
                Button(session.phase == .paired ? "Unpair phone" : "Cancel", role: .destructive) {
                    session.stop()
                }
                .disabled(session.phase == .stopping)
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
            if session.dryRun {
                Text("Test the embedded WebRTC connection. The Mac won’t route audio or share its display. Leave the phone mic off.")
            } else {
                Toggle("Control Skydive’s microphone", isOn: $session.skydive)
                if session.skydive {
                    Text("Your paired phone can open and quit Skydive. Mute its English launcher before using the phone mic.")
                } else {
                    Text("Select BlackHole 2ch in the app where you want to hear your phone. The Mac’s default input stays unchanged.")
                }
                Picker("Connection", selection: $session.tailnet) {
                    Text("WebRTC").tag(false)
                    Text("Tailscale").tag(true)
                }
                .pickerStyle(.segmented)
                .labelsHidden()
                Toggle("Share entire primary screen", isOn: $session.screen)
                Text("Other apps using your Mac input may hear phone audio.")
                    .font(.caption).foregroundStyle(.secondary)
            }
            Button(session.dryRun ? "Start self-test" : "Show pairing QR") { session.start() }
                .buttonStyle(.borderedProminent)
                .controlSize(.large)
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
            Label("Phone paired", systemImage: "checkmark.circle.fill")
                .foregroundStyle(.green).font(.headline)
            if !session.dryRun {
                Text(session.skydive ? "Voice to Skydive" : "Voice to BlackHole 2ch")
                Divider()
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
                "Keep Scubadive running to stay paired. Unpair to revoke access.")
        case .stopping:
            ProgressView("Ending session…").controlSize(.small)
        }
    }
}
