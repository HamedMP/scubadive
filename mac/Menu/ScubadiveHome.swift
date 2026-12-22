import AppKit
import AVFoundation
import SwiftUI

@MainActor final class ScubadiveHome: NSObject, NSWindowDelegate, ObservableObject {
    static let shared = ScubadiveHome()
    enum Page: Hashable { case live, phone, history, settings, guide }
    @Published var page: Page? = .live
    let access = LiveAccess {
        LiveSession.shared.cancelStandby()
        Session.shared.liveAuthorization?.disconnect()
    }
    private var window: NSWindow?
    private var previousApp: NSRunningApplication?

    func trackForegroundApp() {
        let workspace = NSWorkspace.shared
        previousApp = workspace.frontmostApplication
        workspace.notificationCenter.addObserver(self, selector: #selector(leavingApp(_:)),
            name: NSWorkspace.didDeactivateApplicationNotification, object: nil)
    }

    @objc private func leavingApp(_ notification: Notification) {
        guard let app = notification.userInfo?[NSWorkspace.applicationUserInfoKey] as? NSRunningApplication,
              app.processIdentifier != getpid(), app.activationPolicy == .regular else { return }
        previousApp = app
    }
    @Published fileprivate var visible = false
    private var ambience: AVAudioPlayer?
    private var preparingSound: Task<Void, Never>?

    fileprivate var soundAvailable: Bool {
        let phone = Session.shared
        return LiveSession.shared.phase == .idle &&
            !phone.dryRun && !phone.online && !phone.changingAudio && phone.recordingDuration == 0
    }

    fileprivate var canPlaySound: Bool { visible && (page ?? .live) == .live && soundAvailable }

    fileprivate func updateSound(_ enabled: Bool) {
        preparingSound?.cancel()
        preparingSound = nil
        guard enabled, canPlaySound else {
            ambience?.stop()
            ambience = nil
            return
        }
        guard ambience == nil else { return }
        preparingSound = Task { [weak self] in
            let data = await OceanSound.loop.value
            guard !Task.isCancelled, let self, self.canPlaySound, AudioDevices.canPlayRecording,
                  let player = try? AVAudioPlayer(data: data) else { return }
            player.numberOfLoops = -1
            player.volume = 0
            guard player.play() else { return }
            player.setVolume(0.65, fadeDuration: 0.4)
            self.ambience = player
        }
    }

    func windowDidChangeOcclusionState(_ notification: Notification) {
        guard let main = notification.object as? NSWindow, main === window else { return }
        visible = main.occlusionState.contains(.visible) && !main.isMiniaturized
        if !visible { updateSound(false) }
    }

    func show(_ destination: Page? = nil) {
        if destination == nil, window == nil, GettingStarted.shared.offerTour(access: access) { return }
        GettingStarted.shared.dismissTour()
        if let destination { page = destination }
        if window == nil {
            if access.keyStatus.isEmpty { access.refresh() }
            let main = NSWindow(contentRect: .init(x: 0, y: 0, width: 920, height: 640),
                                styleMask: [.titled, .closable, .miniaturizable, .resizable, .fullSizeContentView],
                                backing: .buffered, defer: false)
            main.title = "Scubadive"
            main.titleVisibility = .hidden
            main.titlebarAppearsTransparent = true
            main.isReleasedWhenClosed = false
            main.collectionBehavior = [.moveToActiveSpace, .fullScreenPrimary]
            main.delegate = self
            let host = NSHostingView(rootView: HomeView(home: self, session: .shared, live: .shared, access: access))
            host.sizingOptions = []
            main.contentView = host
            main.contentMinSize = NSSize(width: 780, height: 540)
            main.center()
            window = main
        }
        NSApp.activate()
        if window?.isMiniaturized == true { window?.deminiaturize(nil) }
        window?.makeKeyAndOrderFront(nil)
    }

    func close() { window?.close() }

    func windowWillClose(_ notification: Notification) {
        visible = false
        updateSound(false)
        Session.shared.liveAuthorization?.cancel()
        window = nil
    }

    func suspend() {
        GettingStarted.shared.dismissTour()
        close()
        Session.shared.liveAuthorization?.cancel()
        LiveSession.shared.finish()
    }

    func startLive(handoff: String? = nil, iPhone: LiveIPhone? = nil) {
        let live = LiveSession.shared
        guard live.phase == .idle else {
            if live.phase != .closing { returnToBubble() }
            return
        }
        guard let token = access.takeKey() else { show(.settings); return }
        Session.shared.liveAuthorization?.cancel()
        returnToBubble()
        live.start(key: token, handoff: handoff, iPhone: iPhone)
    }

    func returnToBubble() {
        close()
        // Give the user’s previous app its keyboard focus back. Only the small
        // text editor in the HUD can subsequently take focus on request.
        guard NSApp.isActive, NSApp.keyWindow == nil else { return }
        if let app = previousApp, !app.isTerminated, !app.isHidden,
           app.processIdentifier != getpid(), app.activationPolicy == .regular {
            NSApp.yieldActivation(to: app)
            if app.activate(from: .current, options: []) { return }
        }
        NSApp.deactivate()
    }
}

@MainActor private struct HomeView: View {
    typealias Page = ScubadiveHome.Page
    @ObservedObject var home: ScubadiveHome
    @ObservedObject var session: Session
    @ObservedObject var live: LiveSession
    @ObservedObject var access: LiveAccess
    @State private var hovered: Page?
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @Namespace private var navigationHighlight

    private var pageTransition: AnyTransition {
        reduceMotion ? .opacity : .asymmetric(
            insertion: .opacity.combined(with: .offset(y: 7)), removal: .opacity)
    }
    @AppStorage("home.oceanSound") private var oceanSound = false

    private var soundToggle: some View {
        let label = !home.soundAvailable ? "Ocean sounds paused during calls" :
            oceanSound ? "Mute ocean sounds" : "Play ocean sounds"
        return Button { oceanSound.toggle() } label: {
            Image(systemName: oceanSound && home.soundAvailable ? "speaker.wave.2.fill" : "speaker.slash.fill")
                .font(.system(size: 15, weight: .medium))
                .foregroundStyle(Color.diveInk)
                .contentTransition(.symbolEffect(.replace))
                .frame(width: 42, height: 42)
                .oceanGlass(21)
                .contentShape(Circle())
        }
        .buttonStyle(HomeStartStyle())
        .animation(reduceMotion ? nil : .easeOut(duration: 0.16), value: oceanSound)
        .disabled(!home.soundAvailable)
        .help(label).accessibilityLabel(label)
        .padding(18)
    }

    var body: some View {
        HStack(spacing: 0) {
            sidebar
            ZStack {
                Group {
                    switch home.page ?? .live {
                    case .live: ScrollView { welcome.frame(maxWidth: .infinity) }.scrollBounceBehavior(.basedOnSize).defaultScrollAnchor(.center)
                    case .phone: HomePhone(session: session, canControlDevice: access.ready && live.phase == .idle).padding(.top, 16)
                    case .history: LiveHistoryView().padding(18)
                    case .settings: LiveSettings(live: live, access: access).padding(18)
                    case .guide:
                        SetupGuide(session: session, live: live, visible: home.visible, onSettings: { home.page = .settings },
                                   onPhone: { home.page = .phone }, onDone: { home.page = .live })
                    }
                }
                .transition(pageTransition)
            }
            .frame(maxWidth: .infinity, maxHeight: .infinity)
            .animation(.easeOut(duration: reduceMotion ? 0.1 : 0.2), value: home.page)
        }
        .background {
            OceanBackdrop(paused: !home.visible)
                .overlay(Color.white.opacity(home.page == .guide ? 0.32 : 0))
                .animation(.easeOut(duration: 0.2), value: home.page == .guide)
        }
        .overlay(alignment: .bottomTrailing) {
            if (home.page ?? .live) == .live { soundToggle }
        }
        .onChange(of: home.visible && (home.page ?? .live) == .live && access.ready, initial: true) { _, visible in
            if visible && live.status.isEmpty { live.prepareScreenCall() }
        }
        .onChange(of: oceanSound && home.canPlaySound, initial: true) { _, enabled in home.updateSound(enabled) }
        .foregroundStyle(Color.diveInk).tint(Color.diveLink).environment(\.colorScheme, .light)
        .ignoresSafeArea(.container, edges: .top)
    }

    private var sidebar: some View {
        VStack(alignment: .leading, spacing: 5) {
            HStack(spacing: 8) {
                ScubadiveAvatar(size: 38)
                    .accessibilityHidden(true)
                Text("scubadive").font(DiveStyle.title(23)).tracking(-0.65)
            }.padding(.horizontal, 13).padding(.top, 15).padding(.bottom, 10)
            navigation(.live, "Live", "waveform")
            navigation(.history, "History", "clock.arrow.circlepath")
            navigation(.phone, "Phone", session.online ? "iphone.radiowaves.left.and.right" : "iphone")
            Button {
                home.returnToBubble()
                LiveWorkspace.shared.show()
            } label: {
                HStack {
                    Label("Canvas", systemImage: "pencil.and.scribble")
                    Spacer()
                    Image(systemName: "arrow.up.right").font(.caption).foregroundStyle(.secondary)
                }.padding(.horizontal, 10).frame(minHeight: 40).contentShape(Rectangle())
            }.buttonStyle(.plain).padding(.horizontal, 10)
            Spacer()
            Divider()
            navigation(.guide, "Getting started", "questionmark.circle")
            navigation(.settings, "Settings", "gearshape").padding(.bottom, 16)
        }
        .font(.system(size: 14, weight: .medium))
        .animation(reduceMotion ? nil : .smooth(duration: 0.23), value: home.page)
        .frame(width: 196)
        .oceanGlass(26, sidebar: true)
        // Keep the curved glass edge entirely below the window controls.
        .padding(.leading, 10).padding(.top, 40).padding(.bottom, 10)
        .foregroundStyle(Color.diveInk)
    }

    private func navigation(_ page: Page, _ label: String, _ symbol: String) -> some View {
        Button { home.page = page } label: {
            Label(label, systemImage: symbol)
                .frame(maxWidth: .infinity, minHeight: 40, alignment: .leading)
                .padding(.horizontal, 10)
                .background {
                    if home.page == page {
                        RoundedRectangle(cornerRadius: 12).fill(Color.diveSea.opacity(0.22))
                            .matchedGeometryEffect(id: "selection", in: navigationHighlight)
                    } else {
                        RoundedRectangle(cornerRadius: 12).fill(Color.diveSea.opacity(hovered == page ? 0.1 : 0))
                            .animation(.easeOut(duration: 0.12), value: hovered == page)
                    }
                }
                .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .accessibilityAddTraits(home.page == page ? .isSelected : [])
        .onHover { inside in
            if inside { hovered = page }
            else if hovered == page { hovered = nil }
        }
        .padding(.horizontal, 10)
    }


    private var sharingNote: String {
        let routine = live.preferredApprovals != .review
        if !live.allowDesktop {
            return routine ? "Screen off. Live can open your browser automatically." : "Your screen stays private."
        }
        if live.handsFree { return "OpenAI sees your screen. Mac actions run without review. Move your mouse to pause." }
        return routine ? "OpenAI sees your screen. Routine actions run automatically."
                       : "OpenAI receives video and snapshots. You approve each action request."
    }

    private var welcome: some View {
        VStack(spacing: 15) {
            FloatingAvatar(size: 92, visible: home.visible)
                .frame(width: 200, height: 104)
            Text(live.phase == .idle ? "What can I help with?" : "Scubadive Live")
                .font(DiveStyle.title(41)).minimumScaleFactor(0.75).lineLimit(1)
                .tracking(-1.0).accessibilityAddTraits(.isHeader)

            if live.phase == .idle {
                if !live.status.isEmpty && live.status != "Live ended." {
                    Label {
                        Text(verbatim: live.status).fixedSize(horizontal: false, vertical: true)
                    } icon: { Image(systemName: "exclamationmark.circle.fill") }
                    .font(.callout.weight(.medium)).multilineTextAlignment(.leading)
                    .padding(.horizontal, 15).padding(.vertical, 10)
                    .background(Color.white, in: RoundedRectangle(cornerRadius: 13))
                }
                VStack(spacing: 10) {
                    LiveModePicker(live: live).labelsHidden()
                    Toggle("Share primary screen and allow actions", isOn: $live.sharePreference)
                        .toggleStyle(.switch).controlSize(.small).fixedSize()
                    LiveApprovalPicker(live: live)
                        .controlSize(.small).fixedSize()
                    Text(sharingNote)
                        .font(.callout).foregroundStyle(Color.diveInk.opacity(0.8))
                        .frame(maxWidth: 350, minHeight: 34, alignment: .top)
                    if !access.ready {
                        Divider()
                        Label("Add your OpenAI API key in Settings to start Live.", systemImage: "key")
                            .font(.callout.weight(.medium))
                    }
                }.frame(maxWidth: 360).padding(18).oceanGlass(26)
                    .animation(reduceMotion ? nil : .smooth(duration: 0.2), value: live.allowDesktop)
                Button {
                    if access.ready { home.startLive() } else { home.page = .settings }
                } label: {
                    Label(access.ready ? "Start Live" : "Set up Live", systemImage: live.textMode ? "keyboard" : "waveform")
                        .font(.system(size: 16, weight: .semibold))
                        .foregroundStyle(Color.white)
                        .padding(.horizontal, 30).padding(.vertical, 13)
                        .background(Color.diveInk, in: Capsule())
                        .contentShape(Capsule())
                }
                .buttonStyle(HomeStartStyle())
                .onHover { if $0 && access.ready { live.prepareScreenCall() } }
            } else {
                Text(verbatim: live.status).font(.title3)
                HStack {
                    if live.offscreen {
                        Button("Show workspace") { LiveHUD.shared.previewTask(true) }
                    } else { Button("Back to bubble") { home.returnToBubble() } }
                    Button("End Live", role: .destructive) { live.stop() }
                }.controlSize(.large).disabled(live.phase == .closing)
            }
        }
        .frame(maxWidth: 480).multilineTextAlignment(.center).padding(24)
        .foregroundStyle(Color.diveInk)
    }
}

private struct HomeStartStyle: ButtonStyle {
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    func makeBody(configuration: Configuration) -> some View {
        configuration.label
            .opacity(configuration.isPressed ? 0.88 : 1)
            .scaleEffect(configuration.isPressed && !reduceMotion ? 0.97 : 1)
            .animation(.timingCurve(0.25, 0.46, 0.45, 0.94, duration: 0.15), value: configuration.isPressed)
    }
}

/// Home and setup share a compositor animation instead of scheduling
/// two SwiftUI redraw timelines for a static image. Stop when occluded.
struct FloatingAvatar: View {
    let size: CGFloat
    let visible: Bool
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    var body: some View {
        let avatar = ScubadiveAvatar(size: size).allowsHitTesting(false)
        if visible && !reduceMotion {
            avatar.phaseAnimator([false, true]) { image, raised in
                image.offset(y: raised ? -3 : 3)
            } animation: { _ in .easeInOut(duration: 2.2) }
        } else {
            avatar
        }
    }
}
