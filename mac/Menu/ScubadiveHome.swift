import AppKit
import SwiftUI

@MainActor final class ScubadiveHome: NSObject, NSWindowDelegate, ObservableObject {
    static let shared = ScubadiveHome()
    enum Page: Hashable { case live, phone, settings, guide }
    @Published var page: Page? = .live
    let access = LiveAccess()
    private var window: NSWindow?

    func show(_ destination: Page? = nil) {
        if let destination { page = destination }
        if window == nil {
            let main = NSWindow(contentRect: .init(x: 0, y: 0, width: 920, height: 640),
                                styleMask: [.titled, .closable, .miniaturizable, .resizable, .fullSizeContentView],
                                backing: .buffered, defer: false)
            main.title = "Scubadive"
            main.titleVisibility = .hidden
            main.titlebarAppearsTransparent = true
            main.isReleasedWhenClosed = false
            main.collectionBehavior = [.moveToActiveSpace, .fullScreenPrimary]
            main.sharingType = .none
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
        access.key = ""
        Session.shared.liveAuthorization?.cancel()
        window = nil
    }

    func suspend() {
        close()
        access.key = ""
        Session.shared.liveAuthorization?.cancel()
        LiveSession.shared.finish()
    }

    func startLive() {
        let live = LiveSession.shared
        guard live.phase == .idle else {
            if live.phase != .closing { returnToBubble() }
            return
        }
        guard let token = access.takeKey() else { show(.settings); return }
        Session.shared.liveAuthorization?.cancel()
        returnToBubble()
        live.start(key: token)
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
    private let ocean = Color(red: 0.015, green: 0.46, blue: 0.53)

    var body: some View {
        HStack(spacing: 0) {
            sidebar
            Divider()
            ZStack {
                LinearGradient(colors: [.cyan.opacity(0.06), .mint.opacity(0.09)],
                               startPoint: .topLeading, endPoint: .bottomTrailing)
                switch home.page ?? .live {
                case .live: welcome
                case .phone: HomePhone(session: session).padding(.top, 24)
                case .settings: LiveSettings(live: live, access: access).padding(.top, 24)
                case .guide:
                    SetupGuide(session: session, live: live, onSettings: { home.page = .settings },
                               onPhone: { home.page = .phone }, onDone: { home.page = .live })
                }
            }
        }
        .background(Color(nsColor: .windowBackgroundColor))
        .ignoresSafeArea(.container, edges: .top)
    }

    private var sidebar: some View {
        VStack(alignment: .leading, spacing: 12) {
            HStack(spacing: 8) {
                Image(nsImage: NSApp.applicationIconImage).resizable().frame(width: 38, height: 38).clipShape(RoundedRectangle(cornerRadius: 9))
                Text("Scubadive").font(.system(size: 19, weight: .semibold, design: .rounded))
            }.padding(.horizontal, 13).padding(.top, 45)
            navigation(.live, "Live", "waveform")
            navigation(.phone, "Phone", session.online ? "iphone.radiowaves.left.and.right" : "iphone")
            Button {
                home.close()
                LiveWorkspace.shared.show()
            } label: {
                HStack {
                    Label("Canvas", systemImage: "pencil.and.scribble")
                    Spacer()
                    Image(systemName: "arrow.up.right").font(.caption).foregroundStyle(.secondary)
                }.padding(8).contentShape(Rectangle())
            }.buttonStyle(.plain).padding(.horizontal, 10)
            Spacer()
            Divider()
            navigation(.guide, "Getting started", "questionmark.circle")
            navigation(.settings, "Settings", "gearshape").padding(.bottom, 16)
        }
        .font(.system(size: 14, weight: .medium))
        .frame(width: 200)
        .background(.regularMaterial)
    }

    private func navigation(_ page: Page, _ label: String, _ symbol: String) -> some View {
        Button { home.page = page } label: {
            Label(label, systemImage: symbol)
                .frame(maxWidth: .infinity, alignment: .leading)
                .padding(8).background(home.page == page ? ocean.opacity(0.15) : .clear,
                                       in: RoundedRectangle(cornerRadius: 8))
                .contentShape(Rectangle())
        }.buttonStyle(.plain).padding(.horizontal, 10)
    }

    private var welcome: some View {
        ZStack {
            let deep = Color(red: 0.015, green: 0.065, blue: 0.12)
            deep
            if let surface = SetupGuide.surface {
                GeometryReader { area in
                    Image(nsImage: surface).resizable().scaledToFill()
                        .frame(width: area.size.width, height: area.size.height * 0.58, alignment: .top)
                        .clipped()
                        .overlay(LinearGradient(colors: [deep.opacity(0.32), deep.opacity(0.68), deep],
                                                startPoint: .top, endPoint: .bottom))
                }.accessibilityHidden(true)
            }
            RadialGradient(colors: [.cyan.opacity(0.18), .mint.opacity(0.06), .clear],
                           center: .init(x: 0.5, y: 0.37), startRadius: 10, endRadius: 290)
            VStack(spacing: 17) {
                HomeBubble()
                Text(live.phase == .idle ? "What can I help with?" : "Scubadive Live")
                    .font(.system(size: 33, weight: .semibold, design: .rounded))
                if live.phase == .idle {
                    Text("Talk through an idea, sketch on Canvas or share your screen.")
                        .font(.title3).foregroundStyle(.white.opacity(0.82))
                    if !live.status.isEmpty && live.status != "Live ended." {
                        Text(live.status).foregroundStyle(.orange).lineLimit(4)
                    }
                    Button {
                        if access.ready { home.startLive() } else { home.page = .settings }
                    } label: {
                        Label(access.ready ? "Start Live" : "Set up Live", systemImage: "waveform")
                            .font(.system(size: 16, weight: .semibold))
                            .foregroundStyle(Color(red: 0.01, green: 0.10, blue: 0.15))
                            .padding(.horizontal, 30).padding(.vertical, 13)
                            .background(Color(red: 0.36, green: 0.94, blue: 0.84), in: Capsule())
                            .contentShape(Capsule())
                    }
                    .buttonStyle(.plain)
                    if access.ready {
                        Text(live.allowDesktop ? "Microphone and primary screen · $0.07/min + delegated usage" :
                             "Microphone only · $0.05/min + delegated usage")
                            .font(.callout).foregroundStyle(live.allowDesktop ? Color.orange : .white.opacity(0.78))
                        Button("Call settings and shortcuts") { home.page = .settings }
                            .buttonStyle(.plain).foregroundStyle(.mint)
                    } else {
                        Text("Connect your OpenAI API key in Settings. Your project pays for calls and delegated requests.")
                            .font(.callout).foregroundStyle(.white.opacity(0.78)).frame(maxWidth: 350)
                    }
                } else {
                    Text(verbatim: live.status).font(.title3)
                    HStack {
                        Button("Back to bubble") { home.returnToBubble() }
                        Button("End Live", role: .destructive) { live.stop() }
                    }.controlSize(.large).disabled(live.phase == .closing)
                }
            }.multilineTextAlignment(.center).padding(25)
        }
        .environment(\.colorScheme, .dark)
        .foregroundStyle(.white)
    }
}

private struct HomeBubble: View {
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @State private var entered = Date()
    var body: some View {
        TimelineView(.animation(minimumInterval: 1.0 / 24, paused: reduceMotion)) { time in
            let age = max(0, time.date.timeIntervalSince(entered))
            let phase = reduceMotion ? 0.35 : (age / 5).truncatingRemainder(dividingBy: 1)
            WaterBadge(phase: phase, pop: reduceMotion ? 1 : min(1, age / 0.65), speaking: false)
                .scaleEffect(2)
                .offset(y: reduceMotion ? 0 : sin(age * 1.6) * 2.5)
        }
        .frame(width: 200, height: 154)
        .accessibilityHidden(true)
    }
}
