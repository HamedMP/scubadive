import SwiftUI
import Combine
#if canImport(ScubadiveAccount)
import ScubadiveAccount
#endif

// Monochrome version of the pearl and bubble, drawn at menu bar scale.
// Template images follow macOS tint changes and selection highlighting.
enum DiveMask {
    static let idle = make(paired: false)
    static let paired = make(paired: true)

    private static func make(paired: Bool) -> NSImage {
        // Keep the status item stationary while the menu is open.
        let size = NSSize(width: 24, height: 18)
        let image = NSImage(size: size, flipped: true) { _ in
            NSColor.black.set()
            let ring = NSBezierPath(ovalIn: NSRect(x: 4, y: 2.5, width: 14.5, height: 14.5))
            ring.lineWidth = 1.65
            ring.stroke()
            NSBezierPath(ovalIn: NSRect(x: 17, y: 0, width: 4.2, height: 4.2)).fill()
            let mask = NSBezierPath(roundedRect: NSRect(x: 6.4, y: 6.2, width: 9.7, height: 6.1), xRadius: 2.8, yRadius: 2.8)
            mask.fill()
            if let context = NSGraphicsContext.current?.cgContext {
                context.saveGState()
                context.setBlendMode(.clear)
                NSBezierPath(ovalIn: NSRect(x: 9.7, y: 10.2, width: 3, height: 4)).fill()
                context.restoreGState()
            }
            if paired { NSBezierPath(ovalIn: NSRect(x: 21, y: 5, width: 2.5, height: 2.5)).fill() }
            return true
        }
        image.isTemplate = true
        image.accessibilityDescription = paired ? "Phone paired" : "No phone paired"
        return image
    }
}

@MainActor final class Delegate: NSObject, NSApplicationDelegate {
    private var statusItem: NSStatusItem?
    private let popover = NSPopover()
    private var statusObserver: AnyCancellable?

    // The full app and Dock icon outlive the optional menu item. Keeping the
    // item out of the SwiftUI scene graph avoids rebuilding the main menu
    // when the active display changes or the status item is absent.
    private func observeMenu() {
        let session = Session.shared
        let live = LiveSession.shared
        statusObserver = Publishers.CombineLatest4(LiveHUD.shared.$menuVisible, session.$online,
                                                   session.$disconnected, live.$phase)
            .sink { [weak self] visible, online, disconnected, phase in
                guard let self else { return }
                guard visible || session.dryRun else {
                    if let item = self.statusItem {
                        self.popover.close()
                        NSStatusBar.system.removeStatusItem(item)
                        self.statusItem = nil
                    }
                    return
                }
                if self.statusItem == nil {
                    self.statusItem = NSStatusBar.system.statusItem(withLength: NSStatusItem.variableLength)
                    self.statusItem?.button?.target = self
                    self.statusItem?.button?.action = #selector(self.toggleMenu(_:))
                }
                let paired = online || phase != .idle
                self.statusItem?.button?.image = paired ? DiveMask.paired : DiveMask.idle
                self.statusItem?.button?.setAccessibilityLabel(phase != .idle ? "Scubadive Live" :
                    paired ? "Scubadive, phone paired" : disconnected ? "Scubadive, disconnected" :
                    "Scubadive, waiting for phone")
            }
    }

    @objc private func toggleMenu(_ sender: NSStatusBarButton) {
        if popover.isShown { popover.performClose(nil); return }
        popover.behavior = .transient
        popover.contentViewController = NSHostingController(rootView: ControlPanel(session: .shared, live: .shared))
        popover.show(relativeTo: sender.bounds, of: sender, preferredEdge: .minY)
    }

    func applicationDidFinishLaunching(_ notification: Notification) {
        DiveStyle.register()
        // Launch with open -n -W --args --check-setup so permissions are
        // evaluated under the app identity, independently of a terminal.
        if CommandLine.arguments.contains("--check-live-access") {
            // Diagnostics must never prompt, fetch a key, or start a session.
            print("Accessibility", AXIsProcessTrusted(), "Screen Recording", CGPreflightScreenCaptureAccess())
            print("Saved project key", LiveKeychain.presence == .saved,
                  "Phone control", UserDefaults.standard.bool(forKey: PhoneLive.automaticPreference))
            exit(0)
        }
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
            #if canImport(ScubadiveAccount)
            if let key = Bundle.main.object(forInfoDictionaryKey: "CLERK_PUBLISHABLE_KEY") as? String {
                AccountControls.configure(key: key)
            }
            #endif
            NSApp.setActivationPolicy(.regular)
            ScubadiveHome.shared.trackForegroundApp()
            Session.shared.configurePhoneLive = { LiveSession.shared.configurePhone($0) }
            LiveSession.shared.loadMemory()
            LiveShortcuts.shared.start()
            LiveHUD.shared.resume()
        }
        observeMenu()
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
        LiveHUD.shared.suspend()
        LiveShortcuts.shared.suspend()
        ScubadiveHome.shared.suspend()
        LiveWorkspace.shared.clear()
        Session.shared.suspendDesktop()
    }

    @objc private func resumeDesktop(_ note: Notification) {
        Session.shared.resumeDesktop()
        if !Session.shared.dryRun {
            LiveShortcuts.shared.resume()
            LiveHUD.shared.resume()
        }
    }

    func applicationShouldTerminateAfterLastWindowClosed(_ sender: NSApplication) -> Bool { false }

    func applicationShouldTerminate(_ sender: NSApplication) -> NSApplication.TerminateReply {
        LiveHUD.shared.suspend()
        ScubadiveHome.shared.suspend()
        return Session.shared.quit()
    }
}

@main @MainActor
struct MenuApp: App {
    @NSApplicationDelegateAdaptor(Delegate.self) private var delegate
    var body: some Scene {
        Settings {
            LiveSettings(live: .shared, access: ScubadiveHome.shared.access)
                .frame(width: 620, height: 560)
        }
        .commands {
            CommandGroup(replacing: .appSettings) {
                Button("Settings…") { ScubadiveHome.shared.show(.settings) }
                    .keyboardShortcut(",", modifiers: .command)
            }
        }
    }
}

@MainActor struct ControlPanel: View {
    @ObservedObject var session: Session
    @ObservedObject var live: LiveSession
    var fromNotch = false
    @AppStorage(LivePlacement.key) private var placement = LivePlacement.notch

    private var launcherVisible: Bool {
        fromNotch && (live.phase == .idle || live.phase == .closing)
    }

    private func shortcut(_ title: String, _ symbol: String, action: @escaping () -> Void) -> some View {
        Button(action: action) {
            Image(systemName: symbol)
                .font(.system(size: 16, weight: .medium))
                .frame(width: 40, height: 40).contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .accessibilityLabel(Text(title))
        .help(Text(title))
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 10) {
            HStack(spacing: 0) {
                Button { ScubadiveHome.shared.show(.live) } label: {
                    HStack(spacing: 8) {
                        ScubadiveAvatar(size: 26)
                        Text("scubadive").font(DiveStyle.title(20)).tracking(-0.7)
                    }.frame(minHeight: 40).contentShape(Rectangle())
                }
                .buttonStyle(.plain).disabled(session.dryRun)
                .accessibilityLabel("Scubadive Home").help("Home")
                Spacer()
                if session.dryRun {
                    Text("Self-test").foregroundStyle(.secondary)
                } else {
                    shortcut("History", "clock.arrow.circlepath") { ScubadiveHome.shared.show(.history) }
                    shortcut("Getting started", "questionmark.circle") { GettingStarted.shared.show() }
                    if !launcherVisible {
                        shortcut("Settings", "gearshape") { ScubadiveHome.shared.show(.settings) }
                    }
                }
            }
            if !session.dryRun {
                HStack {
                    if !launcherVisible && (live.phase == .idle || placement != .menuBar) {
                        Button { ScubadiveHome.shared.startLive() } label: {
                            Label(live.phase == .idle ? (ScubadiveHome.shared.access.ready ? "Start Live" : "Set up Live") :
                                  "Back to Live", systemImage: "waveform")
                        }
                        .buttonStyle(.borderedProminent)
                    }
                    Button { LiveWorkspace.shared.show() } label: {
                        Label("Canvas", systemImage: "pencil.and.scribble")
                    }
                    if live.phase != .idle {
                        Button("End Live", role: .destructive) { live.stop() }
                            .disabled(live.phase == .closing)
                    }
                }
                if live.phase != .idle {
                    if !live.fromPhone {
                        LiveModePicker(live: live)
                        if !live.textMode {
                            HStack {
                                Button(live.muted ? "Unmute mic" : "Mute mic") { live.toggleMute() }
                                    .disabled(live.phase != .talking || live.changingMic)
                                Button(live.quietReplies ? "Unmute replies" : "Mute replies") { live.quietReplies.toggle() }
                            }
                        }
                    }
                    if live.offscreen {
                        Button("Show separate workspace") { LiveHUD.shared.previewTask(true) }
                        Label("Mac video and input paused", systemImage: "rectangle.on.rectangle")
                    } else if live.allowDesktop && live.phase != .closing {
                        if !live.fromPhone {
                            Button("Move to separate workspace") { live.moveTask() }.disabled(!live.canMoveTask)
                        }
                        Label(live.handsFree ? "Sharing screen · Hands-free" : live.phase == .talking ? "Sharing primary screen" : "Starting video…", systemImage: "display")
                    }
                }
                if live.phase == .talking && live.allowBrowsing && !live.offscreen {
                    Button("Show workspace browser") { LiveWorkspace.shared.showBrowser() }
                }
                if live.phase == .idle {
                    Toggle("Share primary screen and allow actions", isOn: $live.sharePreference)
                        .toggleStyle(.switch).controlSize(.small)
                    if !launcherVisible {
                        LiveApprovalPicker(live: live)
                        Text("Live uses your paid OpenAI project.").font(.caption).foregroundStyle(.secondary)
                    }
                }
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
                    }.frame(minHeight: 40).contentShape(Rectangle())
                }
                .buttonStyle(.plain)
                .help("Pairing, screen sharing and audio controls")
                if session.rememberedPairID != nil {
                    PhoneLiveAccess(pairing: session, compact: true)
                }
                if session.phase == .paired && (session.screen || (session.trusted && !session.storageError)) {
                    HStack {
                        if session.screen {
                            Button("Stop sharing screen") { session.toggleScreen() }.disabled(session.changingScreen)
                                .help("Stop sharing your primary screen with your phone")
                        }
                        if session.trusted && !session.storageError {
                            Button("Disconnect") { session.disconnect() }
                        }
                    }
                }
            }
            Divider()
            Button("Quit Scubadive") { NSApp.terminate(nil) }
                .keyboardShortcut("q")
                .buttonStyle(.plain)
        }
        .padding(.horizontal, 18).padding(.vertical, 12)
        .frame(width: 336, alignment: .leading)
        .fixedSize(horizontal: false, vertical: true)
    }
}
