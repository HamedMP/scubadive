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
        if !Session.shared.dryRun {
            NSApp.setActivationPolicy(.regular)
            LiveShortcuts.shared.start()
        }
        Session.shared.resumeDesktop()
        if !Session.shared.dryRun && !CommandLine.arguments.contains("--background") {
            ScubadiveHome.shared.show()
        }
    }

    // Finder, Spotlight and Launchpad send a reopen event when the menu
    // helper is already running. A status item alone is not a visible Home.
    func applicationShouldHandleReopen(_ sender: NSApplication, hasVisibleWindows flag: Bool) -> Bool {
        guard !Session.shared.dryRun else { return false }
        ScubadiveHome.shared.show()
        return false
    }

    @objc private func suspendDesktop(_ note: Notification) {
        LiveShortcuts.shared.suspend()
        ScubadiveHome.shared.suspend()
        LiveWorkspace.shared.clear()
        Session.shared.suspendDesktop()
    }

    @objc private func resumeDesktop(_ note: Notification) {
        Session.shared.resumeDesktop()
        if !Session.shared.dryRun { LiveShortcuts.shared.resume() }
    }

    func applicationShouldTerminateAfterLastWindowClosed(_ sender: NSApplication) -> Bool { false }

    func applicationShouldTerminate(_ sender: NSApplication) -> NSApplication.TerminateReply {
        ScubadiveHome.shared.suspend()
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
        .commands {
            CommandGroup(replacing: .appSettings) {
                Button("Settings…") { ScubadiveHome.shared.show(.settings) }
                    .keyboardShortcut(",", modifiers: .command)
            }
        }
    }
}

@MainActor private struct ControlPanel: View {
    @ObservedObject var session: Session
    @ObservedObject var live: LiveSession
    @State private var quickControls = false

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
                    Button { ScubadiveHome.shared.startLive() } label: {
                        Label(live.phase == .idle ? "Start Live" : "Back to bubble", systemImage: "waveform")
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
                if live.phase == .idle { Text("Live uses your paid OpenAI project.").font(.caption) }
            }
            Divider()
            if session.dryRun || (session.busy && session.phase != .paired) {
                PhoneControls(session: session, compact: true)
            } else {
                Button { ScubadiveHome.shared.show(.phone) } label: {
                    HStack {
                        Label(session.online ? "Phone connected" : session.trusted ? "Paired phone" : "Pair a phone",
                              systemImage: "iphone")
                        Spacer()
                        Image(systemName: "chevron.right").foregroundStyle(.secondary)
                    }.contentShape(Rectangle())
                }
                .buttonStyle(.plain)
                if session.screen && session.phase == .paired && !quickControls {
                    Label("Sharing the entire primary screen", systemImage: "display").foregroundStyle(.orange)
                    Button("Stop sharing") { session.toggleScreen() }.disabled(session.changingScreen)
                }
                DisclosureGroup("Phone controls", isExpanded: $quickControls) {
                    PhoneControls(session: session, compact: true).padding(.top, 8)
                }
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
}
