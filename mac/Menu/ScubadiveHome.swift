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

    func startLive(handoff: String? = nil) {
        let live = LiveSession.shared
        guard live.phase == .idle else {
            if live.phase != .closing { returnToBubble() }
            return
        }
        guard let token = access.takeKey() else { show(.settings); return }
        Session.shared.liveAuthorization?.cancel()
        returnToBubble()
        live.start(key: token, handoff: handoff)
    }

    func returnToBubble() {
        close()
        // Give the user’s previous app its keyboard focus back. Only the small
        // text editor in the HUD can subsequently take focus on request.
        if NSApp.isActive { NSApp.deactivate() }
    }
}

@MainActor private struct HomeView: View {
    typealias Page = ScubadiveHome.Page
    @ObservedObject var home: ScubadiveHome
    @ObservedObject var session: Session
    @ObservedObject var live: LiveSession
    @ObservedObject var access: LiveAccess
    @State private var hovered: Page?
    @AppStorage("home.oceanSound") private var oceanSound = false

    private var soundToggle: some View {
        let label = !home.soundAvailable ? "Ocean sounds paused during calls" :
            oceanSound ? "Mute ocean sounds" : "Play ocean sounds"
        return Button { oceanSound.toggle() } label: {
            Image(systemName: oceanSound && home.soundAvailable ? "speaker.wave.2.fill" : "speaker.slash.fill")
                .font(.system(size: 15, weight: .medium))
                .foregroundStyle(.white)
                .frame(width: 38, height: 38)
                .oceanGlass(19)
                .contentShape(Circle())
        }
        .buttonStyle(.plain)
        .disabled(!home.soundAvailable)
        .help(label).accessibilityLabel(label)
        .padding(18)
    }

    var body: some View {
        HStack(spacing: 0) {
            sidebar
            ZStack {
                switch home.page ?? .live {
                case .live: welcome
                case .phone: HomePhone(session: session).padding(.top, 16)
                case .history: LiveHistoryView().padding(18)
                case .settings: LiveSettings(live: live, access: access).padding(18)
                case .guide:
                    SetupGuide(session: session, live: live, visible: home.visible, onSettings: { home.page = .settings },
                               onPhone: { home.page = .phone }, onDone: { home.page = .live })
                }
            }.frame(maxWidth: .infinity, maxHeight: .infinity)
        }
        .background {
            OceanBackdrop(paused: !home.visible).overlay(Color(red: 0.01, green: 0.07, blue: 0.14)
                .opacity(home.page == .phone || home.page == .history ? 0.52 : home.page == .settings ? 0.34 : home.page == .guide ? 0.25 : 0))
        }
        .overlay(alignment: .bottomTrailing) {
            if (home.page ?? .live) == .live { soundToggle }
        }
        .onChange(of: oceanSound && home.canPlaySound, initial: true) { _, enabled in home.updateSound(enabled) }
        .environment(\.colorScheme, .dark)
        .ignoresSafeArea(.container, edges: .top)
    }

    private var sidebar: some View {
        VStack(alignment: .leading, spacing: 5) {
            HStack(spacing: 8) {
                ScubadiveAvatar(size: 38)
                    .accessibilityHidden(true)
                Text("Scubadive").font(.system(size: 19, weight: .semibold, design: .rounded))
            }.padding(.horizontal, 13).padding(.top, 15).padding(.bottom, 10)
            navigation(.live, "Live", "waveform")
            navigation(.history, "History", "clock.arrow.circlepath")
            navigation(.phone, "Phone", session.online ? "iphone.radiowaves.left.and.right" : "iphone")
            Button {
                home.close()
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
        .frame(width: 196)
        .oceanGlass(26, sidebar: true)
        // Keep the curved glass edge entirely below the window controls.
        .padding(.leading, 10).padding(.top, 40).padding(.bottom, 10)
        .foregroundStyle(.white)
    }

    private func navigation(_ page: Page, _ label: String, _ symbol: String) -> some View {
        Button { home.page = page } label: {
            Label(label, systemImage: symbol)
                .frame(maxWidth: .infinity, minHeight: 40, alignment: .leading)
                .padding(.horizontal, 10)
                .background(Color.white.opacity(home.page == page ? 0.18 : hovered == page ? 0.09 : 0),
                            in: RoundedRectangle(cornerRadius: 10))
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
        VStack(spacing: 22) {
            FloatingAvatar(size: 120, visible: home.visible)
                .frame(width: 200, height: 154)
            Text(live.phase == .idle ? "What can I help with?" : "Scubadive Live")
                .font(.system(size: 32, weight: .semibold, design: .rounded))
                .tracking(-0.45).accessibilityAddTraits(.isHeader)
                .shadow(color: .black.opacity(0.35), radius: 5, y: 1)
            if live.phase == .idle {
                if !live.status.isEmpty && live.status != "Live ended." {
                    Label {
                        Text(verbatim: live.status).fixedSize(horizontal: false, vertical: true)
                    } icon: { Image(systemName: "exclamationmark.circle.fill") }
                    .font(.callout.weight(.medium)).multilineTextAlignment(.leading)
                    .padding(.horizontal, 15).padding(.vertical, 10)
                    .background(.black.opacity(0.48), in: RoundedRectangle(cornerRadius: 13))
                }
                if access.ready {
                    VStack(spacing: 8) {
                        LiveModePicker(live: live).labelsHidden()
                        Toggle("Share primary screen and allow actions", isOn: $live.sharePreference)
                            .toggleStyle(.switch).controlSize(.small).fixedSize()
                        LiveApprovalPicker(live: live)
                            .controlSize(.small).fixedSize()
                        Text(sharingNote)
                            .font(.callout).foregroundStyle(.white.opacity(0.82))
                            .frame(maxWidth: 350, minHeight: 34, alignment: .top)
                    }
                } else {
                    Text("Save your OpenAI API key in Settings to start a voice call.")
                        .font(.body).foregroundStyle(.white.opacity(0.84)).frame(maxWidth: 310)
                }
                Button {
                    if access.ready { home.startLive() } else { home.page = .settings }
                } label: {
                    Label(access.ready ? "Start Live" : "Set up Live", systemImage: live.textMode ? "keyboard" : "waveform")
                        .font(.system(size: 16, weight: .semibold))
                        .foregroundStyle(Color(red: 0.01, green: 0.10, blue: 0.15))
                        .padding(.horizontal, 30).padding(.vertical, 13)
                        .background(Color(red: 0.36, green: 0.94, blue: 0.84), in: Capsule())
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
        .frame(maxWidth: 420).multilineTextAlignment(.center).padding(24)
        .foregroundStyle(.white)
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
                image.offset(y: raised ? -2 : 2)
            } animation: { _ in .easeInOut(duration: 2.2) }
        } else {
            avatar
        }
    }
}
