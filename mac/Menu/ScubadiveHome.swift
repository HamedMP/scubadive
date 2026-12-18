import AppKit
import SwiftUI

@MainActor final class ScubadiveHome: NSObject, NSWindowDelegate {
    static let shared = ScubadiveHome()
    private var window: NSPanel?

    func show() {
        if window == nil {
            let panel = NSPanel(contentRect: .init(x: 0, y: 0, width: 900, height: 610),
                                styleMask: [.titled, .closable, .resizable, .nonactivatingPanel],
                                backing: .buffered, defer: false)
            panel.title = "Scubadive"
            panel.titleVisibility = .hidden
            panel.titlebarAppearsTransparent = true
            panel.isReleasedWhenClosed = false
            panel.collectionBehavior = [.moveToActiveSpace, .fullScreenAuxiliary]
            panel.hidesOnDeactivate = false
            panel.sharingType = .none
            panel.delegate = self
            let host = NSHostingView(rootView: HomeView(session: .shared, live: .shared))
            host.sizingOptions = []
            panel.contentView = host
            panel.contentMinSize = NSSize(width: 740, height: 510)
            panel.center()
            window = panel
        }
        if window?.isMiniaturized == true { window?.deminiaturize(nil) }
        window?.makeKeyAndOrderFront(nil)
        window?.orderFrontRegardless()
    }

    func close() { window?.close() }

    func windowWillClose(_ notification: Notification) {
        window = nil
    }
}

@MainActor private struct HomeView: View {
    private enum Page: Hashable { case live, phone, settings }
    @State private var page: Page? = .live
    @ObservedObject var session: Session
    @ObservedObject var live: LiveSession
    private let ocean = Color(red: 0.02, green: 0.49, blue: 0.56)

    var body: some View {
        HStack(spacing: 0) {
            sidebar
            Divider()
            ZStack {
                LinearGradient(colors: [.cyan.opacity(0.055), .mint.opacity(0.12)],
                               startPoint: .topLeading, endPoint: .bottomTrailing)
                switch page ?? .live {
                case .live: welcome
                case .phone: HomePhone(session: session)
                case .settings: settings
                }
            }
        }
        .onChange(of: live.phase) { _, phase in
            if phase == .connecting { ScubadiveHome.shared.close() }
        }
    }

    private var sidebar: some View {
        VStack(alignment: .leading, spacing: 12) {
            HStack(spacing: 8) {
                Image(nsImage: DiveMask.paired)
                    .renderingMode(.template).resizable().frame(width: 33, height: 25)
                    .foregroundStyle(LinearGradient(colors: [.mint, .blue], startPoint: .top, endPoint: .bottom))
                    .accessibilityHidden(true)
                Text("Scubadive").font(.system(size: 19, weight: .bold, design: .rounded))
            }
            .padding(.horizontal, 18).padding(.top, 20)

            List(selection: $page) {
                Label("Live", systemImage: "waveform").tag(Page.live)
                HStack {
                    Label("Phone", systemImage: "iphone")
                    Spacer()
                    if session.online {
                        Circle().fill(.green).frame(width: 7, height: 7)
                            .accessibilityLabel("Connected")
                    }
                }.tag(Page.phone)
                Button {
                    ScubadiveHome.shared.close()
                    LiveWorkspace.shared.show()
                } label: {
                    HStack {
                        Label("Canvas", systemImage: "pencil.and.scribble")
                        Spacer()
                        Image(systemName: "arrow.up.right").font(.caption).foregroundStyle(.secondary)
                    }.contentShape(Rectangle())
                }
                .buttonStyle(.plain)
            }
            .listStyle(.sidebar).scrollContentBackground(.hidden)
            .environment(\.defaultMinListRowHeight, 36)
            .tint(ocean)
            Divider()
            Button { page = .settings } label: {
                Label("Settings", systemImage: "gearshape")
                    .frame(maxWidth: .infinity, alignment: .leading)
                    .padding(8).background(page == .settings ? ocean.opacity(0.15) : .clear,
                                           in: RoundedRectangle(cornerRadius: 8))
            }
            .buttonStyle(.plain).padding(.horizontal, 10)
            Button { guide() } label: {
                Label("Getting started", systemImage: "questionmark.circle")
                    .frame(maxWidth: .infinity, alignment: .leading)
            }
            .buttonStyle(.plain).padding(.horizontal, 18).padding(.bottom, 22)
        }
        .font(.system(size: 14, weight: .medium))
        .frame(width: 196)
        .background(.regularMaterial)
    }

    private func guide() {
        ScubadiveHome.shared.close()
        GettingStarted.shared.show()
    }

    private func openLive() {
        ScubadiveHome.shared.close()
        LivePanel.shared.show()
    }

    private var welcome: some View {
        ZStack {
            RadialGradient(colors: [.cyan.opacity(0.18), .mint.opacity(0.06), .clear],
                           center: .init(x: 0.5, y: 0.37), startRadius: 10, endRadius: 290)
            VStack(spacing: 18) {
                HomeBubble()
                Text(live.phase == .idle ? "What can I help with?" : "Scubadive Live")
                    .font(.system(size: 34, weight: .semibold, design: .rounded))
                    .multilineTextAlignment(.center)
                if live.phase == .idle {
                    Text("Talk through an idea, sketch on Canvas or share your screen.")
                        .font(.title3).foregroundStyle(.secondary).multilineTextAlignment(.center)
                    Button(action: openLive) {
                        Label("Open Live", systemImage: "waveform")
                            .font(.headline).padding(.horizontal, 22).padding(.vertical, 6)
                    }
                    .buttonStyle(.borderedProminent).buttonBorderShape(.capsule)
                    .controlSize(.large).tint(ocean)
                    Text("Choose your permissions before starting. OpenAI bills your project for calls and delegated requests.")
                        .font(.callout).foregroundStyle(.secondary)
                        .multilineTextAlignment(.center).frame(maxWidth: 350)
                } else {
                    Text(verbatim: live.status).font(.title3)
                    HStack {
                        Button("Show Live", action: openLive)
                        Button("End Live", role: .destructive) { live.stop() }
                    }.controlSize(.large).disabled(live.phase == .closing)
                }
            }
            .padding(28)
        }
    }

    private var settings: some View {
        Form {
            Section("Live") {
                LabeledContent("API key and call options") {
                    Button("Open Live", action: openLive).disabled(live.phase != .idle)
                }
                LabeledContent("Permissions and setup") {
                    Button("Getting started", action: guide)
                }
            }
            Section("System Settings") {
                LabeledContent("Microphone and speakers") {
                    Button("Sound…") {
                        NSWorkspace.shared.open(URL(string: "x-apple.systempreferences:com.apple.Sound-Settings.extension")!)
                    }
                }
                LabeledContent("App permissions") {
                    Button("Privacy & Security…") {
                        NSWorkspace.shared.open(URL(string: "x-apple.systempreferences:com.apple.preference.security?Privacy")!)
                    }
                }
            }
        }.formStyle(.grouped).scrollContentBackground(.hidden)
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

@MainActor private struct HomePhone: View {
    @ObservedObject var session: Session
    @State private var confirmRemoval = false

    private var status: String {
        if session.storageError { return "Check Keychain access" }
        switch session.phase {
        case .idle:
            if session.disconnected { return "Disconnected" }
            return session.trusted ? "Paired · Offline" : "Connect your phone"
        case .checking: return "Checking access…"
        case .waiting: return "Preparing connection…"
        case .scan: return "Scan the QR code"
        case .approve: return "Confirm your phone"
        case .confirming: return "Confirming connection…"
        case .paired: return session.online ? "Connected" : "Waiting for your phone"
        case .stopping: return "Disconnecting…"
        }
    }

    private var guidance: String {
        if session.storageError { return "Unlock your Mac’s Keychain, then retry." }
        switch session.phase {
        case .idle:
            return session.trusted
                ? "Choose Reconnect here, then open Scubadive on your phone."
                : "Open the dive mask in the menu bar, choose WebRTC and click Show pairing QR. Use your camera or the Scubadive iPhone app to scan it."
        case .scan: return "Open the dive mask in the menu bar to see your private QR code."
        case .approve: return "Enter the six digits shown on your phone in the dive mask menu."
        case .paired:
            if !session.online { return "Open Scubadive on the paired phone to reconnect." }
            return session.paused ? "Phone audio is paused on this Mac." :
                "Control the microphone on your phone. The dive mask menu has screen sharing and audio options."
        default: return ""
        }
    }

    var body: some View {
        Form {
            Section("Phone") {
                Label(status, systemImage: session.online ? "iphone.radiowaves.left.and.right" : "iphone")
                    .font(.title2.bold())
                if !guidance.isEmpty { Text(guidance).foregroundStyle(.secondary) }
                if !session.message.isEmpty { Text(verbatim: session.message) }
                if session.phase == .paired && session.screen {
                    Label("Sharing the entire primary screen", systemImage: "display").foregroundStyle(.orange)
                }
                connectionActions
            }
            if session.phase == .idle || session.phase == .paired {
                Section("Audio") {
                    Button(session.phase == .paired && session.paused ? "Resume phone audio" : "Restore Mac audio") {
                        session.audioButton()
                    }
                    .disabled(session.changingAudio)
                    if !session.audioNotice.isEmpty { Text(verbatim: session.audioNotice) }
                }
            }
            Section {
                Button("Getting started") {
                    ScubadiveHome.shared.close()
                    GettingStarted.shared.show()
                }
            }
        }
        .formStyle(.grouped).scrollContentBackground(.hidden)
        .confirmationDialog("Unpair this phone?", isPresented: $confirmRemoval) {
            Button("Unpair phone", role: .destructive) { session.unpair() }
            Button("Cancel", role: .cancel) {}
        } message: {
            Text("This ends the connection and removes the Mac’s approval. To connect again, scan a new QR code.")
        }
    }

    @ViewBuilder private var connectionActions: some View {
        if session.storageError && session.phase == .idle {
            Button("Retry Keychain") { session.resumeDesktop() }
        }
        if session.trusted && !session.storageError && session.phase != .stopping {
            if session.phase == .idle {
                Button("Reconnect") { session.reconnect() }
                    .buttonStyle(.borderedProminent).disabled(session.changingAudio)
            } else if !session.disconnected {
                Button("Disconnect") { session.disconnect() }
            }
        }
        if session.trusted || session.storageError || session.phase == .paired {
            Button("Unpair phone…", role: .destructive) { confirmRemoval = true }
                .disabled(session.phase == .stopping)
        } else if session.busy && session.phase != .stopping {
            Button("Cancel pairing") { session.stop() }
        }
    }
}
