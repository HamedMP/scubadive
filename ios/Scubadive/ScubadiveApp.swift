import AVFoundation
import ClerkKit
import SwiftUI
import VisionKit

@main
@MainActor
struct ScubadiveApp: App {
    // Builds without an account provider never access the unconfigured singleton.
    private static let account: Clerk? = {
        guard let value = Bundle.main.object(forInfoDictionaryKey: "CLERK_PUBLISHABLE_KEY") as? String else { return nil }
        let key = value.trimmingCharacters(in: .whitespacesAndNewlines)
        guard key.hasPrefix("pk_test_") || key.hasPrefix("pk_live_") else { return nil }
        Clerk.configure(publishableKey: key)
        return Clerk.shared
    }()

    init() {
        _ = Self.account
    }

    var body: some Scene {
        WindowGroup {
            DiveView()
                .environment(Self.account)
                .preferredColorScheme(.dark)
        }
    }
}

private let mint = Color(red: 0.34, green: 1, blue: 0.86)
private let deep = Color(red: 0, green: 0.18, blue: 0.25)

struct DivePressStyle: ButtonStyle {
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @Environment(\.isEnabled) private var enabled

    func makeBody(configuration: Configuration) -> some View {
        configuration.label
            .opacity(!enabled ? 0.5 : configuration.isPressed ? 0.82 : 1)
            .scaleEffect(configuration.isPressed && !reduceMotion ? 0.97 : 1)
            .animation(.timingCurve(0.25, 0.46, 0.45, 0.94, duration: 0.15), value: configuration.isPressed)
    }
}

struct DiveMask: Shape {
    func path(in rect: CGRect) -> Path {
        var path = Path()
        path.move(to: CGPoint(x: 3, y: 19))
        path.addCurve(to: CGPoint(x: 19, y: 6), control1: CGPoint(x: 3, y: 8), control2: CGPoint(x: 8, y: 6))
        path.addLine(to: CGPoint(x: 21, y: 6))
        path.addCurve(to: CGPoint(x: 37, y: 19), control1: CGPoint(x: 32, y: 6), control2: CGPoint(x: 37, y: 8))
        path.addCurve(to: CGPoint(x: 27, y: 29), control1: CGPoint(x: 37, y: 25), control2: CGPoint(x: 33, y: 29))
        path.addCurve(to: CGPoint(x: 20, y: 23), control1: CGPoint(x: 22, y: 29), control2: CGPoint(x: 22, y: 23))
        path.addCurve(to: CGPoint(x: 13, y: 29), control1: CGPoint(x: 18, y: 23), control2: CGPoint(x: 18, y: 29))
        path.addCurve(to: CGPoint(x: 3, y: 19), control1: CGPoint(x: 6, y: 29), control2: CGPoint(x: 3, y: 25))
        path.closeSubpath()
        path.move(to: CGPoint(x: 9, y: 17))
        path.addQuadCurve(to: CGPoint(x: 15, y: 12), control: CGPoint(x: 9, y: 12))
        return path.applying(CGAffineTransform(scaleX: rect.width / 40, y: rect.height / 36))
    }
}

struct DiveView: View {
    @StateObject private var session = Session()
    @Environment(\.scenePhase) private var scenePhase
    @State private var scanning = false
    @State private var manual = false
    @State private var entry = ""
    @State private var cameraError = false
    @State private var confirmStop = false
    @State private var expanded = false
    @State private var position = ScreenPosition()
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    private var fullscreen: Bool {
        expanded && session.viewing && session.frame != nil && scenePhase == .active
    }

    var body: some View {
        ZStack {
            if session.mode == .live {
                LiveView(session: session)
            } else {
                phone
            }
        }
        #if DEBUG && targetEnvironment(simulator)
        .task { await simulatorSmoke(session) }
        #endif
        .onChange(of: scenePhase) { _, phase in
            if phase != .active { confirmStop = false }
            if phase == .background { session.setForeground(false) }
            if phase == .active { session.setForeground(true) }
            if phase == .inactive { session.hideScreen() }
        }
    }

    private var phone: some View {
        GeometryReader { proxy in
            ScrollView {
                let compact = session.viewing || proxy.size.height < 705
                VStack(spacing: compact ? 10 : 22) {
                    HStack {
                        HStack(spacing: 7) {
                            DiveMask()
                                .stroke(style: StrokeStyle(lineWidth: 3, lineCap: .round))
                                .frame(width: 34, height: 30.6)
                                .accessibilityHidden(true)
                            ViewThatFits(in: .horizontal) {
                                Text("Scubadive").font(.title2.bold()).tracking(-0.7).fixedSize()
                                Text("Scubadive").font(.headline).fixedSize()
                                Color.clear.frame(width: 0, height: 0).accessibilityHidden(true)
                            }
                        }
                        Spacer()
                        if session.connected || session.phase == .reconnecting {
                            Button { session.openLive() } label: {
                                Label("Live", systemImage: "waveform")
                                    .font(.subheadline.bold()).padding(.horizontal, 12).frame(minHeight: 44)
                                    .background(.black.opacity(0.24), in: Capsule())
                            }
                            .layoutPriority(1)
                            .disabled(!session.canOpenLive)
                            .accessibilityHint(session.canOpenLive ? "Open Scubadive Live" : "Mute the phone microphone first")
                        }
                        if session.connected {
                            ViewThatFits(in: .horizontal) {
                                HStack(spacing: 7) {
                                    Circle().fill(mint).frame(width: 8, height: 8)
                                    Text("Connected").font(.footnote.weight(.medium))
                                }.fixedSize()
                                Circle().fill(mint).frame(width: 8, height: 8).accessibilityLabel("Connected")
                            }
                        }
                    }
                    Spacer(minLength: 0)
                    switch session.phase {
                    case .idle: welcome
                    case .pairing: pairing
                    case .disconnected: disconnected
                    default: controls(width: min(proxy.size.width, 650), height: proxy.size.height)
                    }
                    if !session.message.isEmpty {
                        Text(session.message).font(.callout).foregroundStyle(.white.opacity(0.9))
                    }
                    if session.phase != .idle {
                        Spacer(minLength: 0)
                        footer
                    }
                }
                .fontDesign(.rounded)
                .multilineTextAlignment(.center)
                .padding(.horizontal, 24)
                .padding(.vertical, compact ? 10 : 24)
                .frame(maxWidth: 650)
                .frame(maxWidth: .infinity, minHeight: proxy.size.height)
            }
            .scrollBounceBehavior(.basedOnSize)
        }
        .background {
            GeometryReader { proxy in
                Image("Ocean").resizable().scaledToFill()
                    .frame(width: proxy.size.width, height: proxy.size.height)
                    .clipped()
                    .overlay(LinearGradient(stops: [
                        .init(color: deep.opacity(0.88), location: 0),
                        .init(color: deep.opacity(0.65), location: 0.11),
                        .init(color: .clear, location: 0.27),
                        .init(color: .black.opacity(0.55), location: 1)
                    ], startPoint: .top, endPoint: .bottom))
            }
            .background(deep)
            .ignoresSafeArea()
        }
        .allowsHitTesting(!fullscreen)
        .accessibilityHidden(fullscreen)
        .overlay {
            if fullscreen, let frame = session.frame {
                expandedScreen(frame)
                    .transition(reduceMotion ? .identity : .opacity.combined(with: .scale(scale: 0.96)))
            }
        }
        .statusBarHidden(fullscreen)
        .onChange(of: session.viewing) { _, visible in
            if !visible {
                expanded = false
                position = ScreenPosition()
            }
        }
        .foregroundStyle(.white)
        .buttonStyle(.plain)
        .sheet(isPresented: $scanning) {
            NavigationStack {
                Scanner(found: { code in
                    scanning = false
                    session.pair(code)
                }, unavailable: {
                    scanning = false
                    cameraError = true
                })
                .navigationTitle("Scan laptop QR code")
                .navigationBarTitleDisplayMode(.inline)
                .toolbar { Button("Cancel") { scanning = false } }
            }
        }
        .sheet(isPresented: $manual, onDismiss: { entry = "" }) {
            NavigationStack {
                Form {
                    SecureField("20-character code or HTTPS link", text: $entry)
                        .autocorrectionDisabled().textInputAutocapitalization(.never)
                        .keyboardType(.asciiCapable)
                    Button("Connect") {
                        session.pair(entry)
                        entry = ""
                        manual = false
                    }.disabled(Invitation(entry) == nil)
                }
                .navigationTitle("Pair manually")
                .navigationBarTitleDisplayMode(.inline)
                .toolbar { Button("Cancel") { manual = false } }
            }
            .presentationDetents([.medium, .large])
        }
        .alert("Camera unavailable", isPresented: $cameraError) {
            Button("Enter code") { manual = true }
            Button("Cancel", role: .cancel) {}
        } message: { Text("Check camera access in Settings or enter the code from your laptop.") }
        .onChange(of: session.skydiveAvailable) { _, available in
            if !available { confirmStop = false }
        }
        .onReceive(NotificationCenter.default.publisher(for: AVAudioSession.interruptionNotification)) { _ in
            session.mute("Audio interrupted. Tap to unmute.")
        }
        .onReceive(NotificationCenter.default.publisher(for: AVAudioSession.routeChangeNotification)) { note in
            if let reason = note.userInfo?[AVAudioSessionRouteChangeReasonKey] as? UInt,
               reason == AVAudioSession.RouteChangeReason.oldDeviceUnavailable.rawValue {
                session.mute("Audio device disconnected. Tap to unmute.")
            }
        }
    }

    private var footer: some View {
        ViewThatFits(in: .horizontal) {
            HStack(spacing: 12) { sessionActions }.fixedSize(horizontal: true, vertical: false)
            VStack(spacing: 8) { sessionActions }
        }
        .font(.subheadline.weight(.semibold))
    }

    @ViewBuilder private var sessionActions: some View {
        if session.connected {
            Menu {
                if session.voiceTools && session.phase == .muted {
                    Button { session.toggle(test: true) } label: {
                        Label("Test my voice · 5s", systemImage: "waveform")
                    }
                    Divider()
                }
                if session.skydiveAvailable {
                    if session.voiceTools {
                        Button { session.runSkydive(.muteSkydive) } label: {
                            Label("Mute Skydive", systemImage: "mic.slash")
                        }
                        if session.phase == .muted {
                            Button { session.toggle() } label: {
                                Label("Unmute Skydive", systemImage: "mic")
                            }
                        }
                    }
                    Button { session.runSkydive(.open) } label: {
                        Label("Open Skydive", systemImage: "arrow.up.forward.app")
                    }
                    if session.inputAvailable {
                        Menu {
                            Button("Built-in microphone") { session.runSkydive(.macInput) }
                            Button("Phone (virtual mic)") { session.runSkydive(.phoneInput) }
                        } label: { Label("Mac input", systemImage: "mic") }
                    }
                    Button(role: .destructive) { confirmStop = true } label: {
                        Label("Stop Skydive", systemImage: "stop.circle")
                    }
                    Divider()
                }
                Toggle("Keep speaking in background", isOn: $session.backgroundVoice)
                Divider()
                Button(role: .destructive) { session.end() } label: {
                    Label("Unpair", systemImage: "xmark.circle")
                }
            } label: {
                HStack(spacing: 7) {
                    if session.skydiveAction != nil { ProgressView().tint(.white).controlSize(.small) }
                    Text(session.skydiveAvailable ? "Skydive" : "Options")
                    Image(systemName: "chevron.down").font(.caption.weight(.bold))
                }
                .padding(.horizontal, 18).frame(minHeight: 48)
                .background(deep.opacity(0.85), in: Capsule())
                .overlay(Capsule().stroke(.white.opacity(0.35)))
            }
            .accessibilityHint("Includes background microphone settings and Unpair.")
            .disabled(session.skydiveAction != nil)
            .confirmationDialog("Stop Skydive on your Mac?", isPresented: $confirmStop, titleVisibility: .visible) {
                Button("Stop Skydive", role: .destructive) { session.runSkydive(.stop) }
                Button("Cancel", role: .cancel) {}
            } message: {
                Text("This mutes your phone and asks Skydive to quit. Work in progress may be interrupted. Your phone stays paired.")
            }
        }
        let disconnect = session.connected || session.phase == .reconnecting
        Button {
            if disconnect { session.disconnect() } else { session.end() }
        } label: {
            Label(disconnect ? "Disconnect" : session.phase == .pairing ? "Cancel" : "Unpair",
                  systemImage: disconnect ? "power" : "xmark.circle")
                .padding(.horizontal, 18).frame(minHeight: 48)
                .background(.black.opacity(0.18), in: Capsule())
                .overlay(Capsule().stroke(.white.opacity(0.4)))
        }
        .accessibilityHint(disconnect ? "Stay paired without automatically reconnecting." : "")
    }

    private var liveButton: some View {
        Button { session.openLive() } label: {
            Label("Scubadive Live", systemImage: "waveform")
                .font(.subheadline.weight(.semibold))
                .frame(maxWidth: .infinity, minHeight: 48)
                .background(deep.opacity(0.85), in: Capsule())
                .overlay(Capsule().stroke(.white.opacity(0.35)))
        }
    }

    private var disconnected: some View {
        VStack(spacing: 16) {
            Image(systemName: "mic.slash.fill").font(.largeTitle).accessibilityHidden(true)
            Text("Disconnected").font(.title.bold())
            Text("Still paired. Your microphone stays off until you turn it on.")
                .foregroundStyle(.white.opacity(0.88))
            Button { session.reconnect() } label: {
                Label("Reconnect", systemImage: "arrow.clockwise")
                    .font(.headline).frame(maxWidth: .infinity, minHeight: 56)
                    .foregroundStyle(deep).background(mint, in: Capsule())
            }
            liveButton
        }
    }

    private var welcome: some View {
        VStack(alignment: .leading, spacing: 16) {
            Text(session.mode == .pairForLive ? "Pair your Mac" : "Your voice,\non your laptop.")
                .font(.system(size: 46, weight: .semibold)).tracking(-2)
                .minimumScaleFactor(0.7)
            Text(session.mode == .pairForLive
                 ? "On your Mac, open Scubadive → Phone. Choose WebRTC and Show pairing QR. Pairing won’t turn on your iPhone microphone."
                 : "Open Scubadive on your laptop. Scan its QR code to use your iPhone as a microphone.")
                .font(.body).foregroundStyle(.white.opacity(0.88))
            Button {
                Task {
                    guard DataScannerViewController.isSupported,
                          await AVCaptureDevice.requestAccess(for: .video),
                          DataScannerViewController.isAvailable else {
                        cameraError = true
                        return
                    }
                    scanning = true
                }
            } label: {
                Label("Scan QR code", systemImage: "qrcode.viewfinder")
                    .font(.headline).frame(maxWidth: .infinity, minHeight: 58)
                    .foregroundStyle(deep).background(mint, in: Capsule())
            }
            .buttonStyle(DivePressStyle())
            .padding(.top, 16)
            Button { manual = true } label: {
                Text("Enter code instead").font(.subheadline.weight(.semibold))
                    .frame(maxWidth: .infinity, minHeight: 44).contentShape(Rectangle())
            }
            liveButton
            HStack(spacing: 22) {
                Link(destination: URL(string: "https://scubadive.dev/privacy")!) {
                    Text("Privacy").frame(minWidth: 44, minHeight: 44).contentShape(Rectangle())
                }
                Link(destination: URL(string: "https://scubadive.dev/support")!) {
                    Text("Help").frame(minWidth: 44, minHeight: 44).contentShape(Rectangle())
                }
            }
            .font(.footnote.weight(.medium))
            .frame(maxWidth: .infinity, minHeight: 44)
        }
        .multilineTextAlignment(.leading)
    }

    private var pairing: some View {
        VStack(spacing: 20) {
            Text(session.code).font(.system(size: 44, weight: .bold, design: .monospaced))
                .tracking(4).minimumScaleFactor(0.7)
                .padding().foregroundStyle(deep).background(.white, in: RoundedRectangle(cornerRadius: 22))
                .privacySensitive()
                .accessibilityLabel(session.code.map(String.init).joined(separator: " "))
            Text("Pair your iPhone").font(.title.bold())
            Text("Enter these six digits on your laptop within one minute.").foregroundStyle(.white.opacity(0.85))
            Text(session.partner).font(.footnote).lineLimit(2)
        }
    }

    private func setExpanded(_ value: Bool) {
        withAnimation(reduceMotion ? nil : .smooth(duration: 0.25)) { expanded = value }
    }

    private func expandedScreen(_ frame: UIImage) -> some View {
        ZStack(alignment: .top) {
            ScreenView(frame: frame, position: position)
                .ignoresSafeArea()
                .privacySensitive()
            HStack {
                Button { setExpanded(false) } label: {
                    Image(systemName: "arrow.down.right.and.arrow.up.left")
                        .frame(width: 48, height: 48)
                        .background(.black.opacity(0.7), in: Circle())
                }
                .accessibilityLabel("Exit full screen")
                .accessibilityIdentifier("screen.collapse")
                Spacer()
                let live = session.phase == .live
                let pending = session.phase == .starting
                Button { session.toggle() } label: {
                    Image(systemName: pending ? "xmark" : live ? "mic.fill" : "mic.slash.fill")
                        .frame(width: 48, height: 48)
                        .foregroundStyle(live ? deep : .white)
                        .background(live ? mint : .black.opacity(0.7), in: Circle())
                }
                .disabled(session.skydiveAction != nil)
                .accessibilityLabel(live ? "Mute microphone" : pending ? "Cancel microphone" : "Unmute microphone")
            }
            .font(.title3.weight(.semibold))
            .padding(12)
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity)
        .background(Color.black.ignoresSafeArea())
        .accessibilityAction(.escape) { setExpanded(false) }
    }

    private var screenButtons: some View {
        ViewThatFits(in: .horizontal) {
            HStack(spacing: 12) { screenActions }.fixedSize(horizontal: true, vertical: false)
            VStack(spacing: 8) { screenActions }
        }
        .font(.subheadline.weight(.semibold))
        .disabled(!session.connected)
    }

    @ViewBuilder private var screenActions: some View {
        Button {
            if session.viewing { session.hideScreen() } else { session.showScreen() }
        } label: {
            Label(session.viewing ? "Hide screen" : "View screen",
                  systemImage: session.viewing ? "eye.slash" : "display")
                .padding(.horizontal, 14).frame(minHeight: 44)
                .background(deep.opacity(0.94), in: Capsule())
                .overlay(Capsule().stroke(.white.opacity(0.32)))
        }
        if session.frame != nil {
            Button { setExpanded(true) } label: {
                Label("Full screen", systemImage: "arrow.up.left.and.arrow.down.right")
                    .padding(.horizontal, 14).frame(minHeight: 44)
                .background(deep.opacity(0.94), in: Capsule())
                .overlay(Capsule().stroke(.white.opacity(0.32)))
            }
            .accessibilityIdentifier("screen.expand")
        }
    }

    @ViewBuilder private func controls(width: CGFloat, height: CGFloat) -> some View {
        if session.screenAvailable {
            if session.viewing {
                let ratio = session.frame.map { $0.size.height / max(1, $0.size.width) } ?? 0.625
                ZStack {
                    Color.black
                    if let frame = session.frame, scenePhase == .active {
                        if !fullscreen {
                            ScreenView(frame: frame, position: position)
                                .privacySensitive()
                        }
                    } else {
                        ProgressView("Opening screen…")
                    }
                }
                .frame(maxWidth: .infinity)
                .frame(height: min(width * ratio, max(140, height - 338)))
                .padding(.horizontal, -24)
            }
            if session.viewing { screenButtons }
        }
        let live = session.phase == .live
        let pending = session.phase == .starting
        let size: CGFloat = session.viewing ? 80 : min(158, height * 0.21)
        HStack(spacing: 25) {
            Button { session.toggle() } label: {
                ZStack {
                    Circle().fill(live ? mint : .white)
                    if pending || !session.connected {
                        ProgressView().tint(deep).controlSize(.large)
                    } else {
                        Image(systemName: live ? "mic.fill" : "mic.slash.fill")
                            .font(.system(size: size * 0.43)).foregroundStyle(deep)
                    }
                }
                .frame(width: size, height: size)
                .background(Circle().fill(.white.opacity(0.14)).padding(-11))
                .overlay(Circle().stroke(.white.opacity(0.42)).padding(-11))
                .shadow(color: deep.opacity(0.25), radius: 22, y: 12)
            }
            .buttonStyle(DivePressStyle())
            .disabled(!session.connected || session.skydiveAction != nil)
            .accessibilityLabel(live ? "Mute microphone" : pending ? "Cancel microphone" : "Unmute microphone")
            .padding(.vertical, 10)
            if session.viewing {
                VStack(spacing: 4) {
                    meter.frame(maxWidth: 165)
                    Text(live ? (session.testing ? "Recording test" : "Mic is live") : pending ? "Starting mic…" : "Mic muted")
                        .font(.headline)
                }
            }
        }
        if !session.viewing {
            meter
            Text(live ? (session.testing ? "Recording test" : "Mic is live") : pending ? "Starting mic…" : session.connected ? "Mic muted" : "Reconnecting…")
                .font(.title.bold())
            if session.screenAvailable { screenButtons }
        }
        if session.connected && session.backgroundVoice && !session.testing {
            Text("While live, your mic stays on when you lock your iPhone or switch apps.")
                .font(.footnote)
        }
    }

    private var meter: some View {
        HStack(spacing: session.viewing ? 2 : 4) {
            ForEach(session.levels.indices, id: \.self) { i in
                Capsule().fill(session.phase == .live ? mint : .white.opacity(0.6))
                    .frame(width: session.viewing ? 3 : 4, height: 42)
                    .scaleEffect(x: 1, y: CGFloat(4 + 38 * session.levels[i]) / 42)
            }
        }
        .frame(height: 42).accessibilityHidden(true)
    }
}
