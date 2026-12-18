import AVFoundation
import SwiftUI
@preconcurrency import WebRTC

// Only an explicitly remembered hint about where things are is written. Keep it separate
// from credentials, under device file protection and out of iCloud backups.
private enum LiveHint {
    static let directory = URL.applicationSupportDirectory.appendingPathComponent("Live", isDirectory: true)
    static let file = directory.appendingPathComponent("memory.txt")

    static func clipped(_ text: String) -> String {
        var result = ""
        for character in text {
            guard result.utf8.count + character.utf8.count <= 300 else { break }
            result.append(character)
        }
        return result
    }

    static func load() -> String {
        guard let value = try? String(contentsOf: file, encoding: .utf8), value.utf8.count <= 300 else { return "" }
        return value
    }

    static func save(_ value: String) throws {
        if value.isEmpty {
            if FileManager.default.fileExists(atPath: file.path) { try FileManager.default.removeItem(at: file) }
            return
        }
        var folder = directory
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        var options = URLResourceValues()
        options.isExcludedFromBackup = true
        try folder.setResourceValues(options)
        try Data(clipped(value).utf8).write(to: file, options: [.atomic, .completeFileProtection])
    }
}

private let liveAqua = Color(red: 0.34, green: 1, blue: 0.86)

struct LiveView: View {
    @StateObject private var call = LiveCall()
    @ObservedObject var session: Session
    @State private var hosted: Bool
    @State private var invite = ""

    init(session: Session) {
        self.session = session
        _hosted = State(initialValue: !session.canRequestLive)
    }

    @State private var hint = LiveHint.load()
    @State private var hintStatus = ""
    @Environment(\.scenePhase) private var phase
    @Environment(\.dismiss) private var dismiss
    @Environment(\.dynamicTypeSize) private var typeSize

    var body: some View {
        NavigationStack {
            ScrollView {
                VStack(spacing: 18) {
                    if call.phase == .idle {
                        settings
                    } else {
                        activeCall
                    }
                    if !call.notice.isEmpty {
                        Text(call.notice).font(.callout).multilineTextAlignment(.center)
                    }
                }
                .padding(.horizontal, 22).padding(.vertical, 16)
                .frame(maxWidth: 540)
                .frame(maxWidth: .infinity)
            }
            .scrollBounceBehavior(.basedOnSize)
            .scrollDismissesKeyboard(.interactively)
            .safeAreaInset(edge: .bottom, spacing: 0) {
                callAction
                    .frame(maxWidth: 496)
                    .padding(.horizontal, 22).padding(.vertical, 12)
                    .frame(maxWidth: .infinity)
                    .background(.ultraThinMaterial)
            }
            .background {
                RadialGradient(colors: [Color(red: 0.02, green: 0.35, blue: 0.41),
                                        Color(red: 0, green: 0.18, blue: 0.25),
                                        Color(red: 0, green: 0.09, blue: 0.16)],
                               center: .init(x: 0.5, y: 0.17), startRadius: 0, endRadius: 540)
                    .ignoresSafeArea()
            }
            .navigationTitle("Scubadive Live")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) {
                    Button("Done") { dismiss() }.disabled(call.phase != .idle)
                }
            }
        }
        .fontDesign(.rounded)
        .preferredColorScheme(.dark)
        .tint(liveAqua)
        .interactiveDismissDisabled(call.phase != .idle)
        .onChange(of: phase) { _, value in
            if value == .background {
                invite = ""
                call.stop(immediate: true)
            } else if value == .inactive {
                if call.phase == .talking && !call.muted { call.toggleMute() }
                if call.camera != nil { call.stopCamera() }
            }
        }
        .onReceive(NotificationCenter.default.publisher(for: AVAudioSession.interruptionNotification)) { _ in
            call.stop(immediate: true)
        }
        .onDisappear {
            invite = ""
            call.stop(immediate: true)
        }
    }

    private var hostPicker: some View {
        Picker("Call host", selection: $hosted) {
            Text("Paired Mac").tag(false)
            Text("Hosted preview").tag(true)
        }
        .onChange(of: hosted) { _, _ in invite = "" }
    }

    private var settings: some View {
        VStack(alignment: .leading, spacing: 14) {
            VStack(spacing: 12) {
                LiveOrb(size: 84)
                Text("Talk to GPT-Live").font(.title.bold()).accessibilityAddTraits(.isHeader)
            }
            .multilineTextAlignment(.center).frame(maxWidth: .infinity)
            if typeSize.isAccessibilitySize {
                hostPicker.pickerStyle(.menu)
            } else {
                hostPicker.pickerStyle(.segmented)
            }
            VStack(alignment: .leading, spacing: 10) {
                if hosted {
                    SecureField("One-use Scubadive invite", text: $invite)
                        .textInputAutocapitalization(.never).autocorrectionDisabled()
                        .keyboardType(.asciiCapable).privacySensitive()
                        .padding(14).background(.black.opacity(0.25), in: RoundedRectangle(cornerRadius: 14))
                    Text("Enter your host’s 64-character invite. It expires soon and clears when you start.")
                        .font(.footnote)
                    Text("Scubadive receives setup details and your optional hint. The preview host pays for the call.")
                } else if session.canRequestLive {
                    Text("Choose **Allow one phone call** in Live on your Mac. Your Mac receives setup details and your optional hint. Its OpenAI project pays for the call.")
                } else {
                    Text("Connect to the Mac menu app using WebRTC and mute the laptop feed. Private HTTPS and Tailscale don’t support Live setup.")
                }
                Text("Voice and optional camera video go directly to OpenAI. Live can’t control your Mac.")
                    .font(.footnote).foregroundStyle(.white.opacity(0.85))
            }
            .font(.callout)
            Divider()
            DisclosureGroup("Where things are (optional)") {
                VStack(alignment: .leading, spacing: 10) {
                    TextField("Reports in Numbers → Recents. Keys on the counter.", text: $hint, axis: .vertical)
                        .lineLimit(1...4).privacySensitive()
                        .padding(12).background(.black.opacity(0.25), in: RoundedRectangle(cornerRadius: 12))
                        .onChange(of: hint) { _, value in
                            if value.utf8.count > 300 { hint = LiveHint.clipped(value) }
                        }
                    Text("Shared with the selected host and OpenAI when you start. Remember saves it on this iPhone for future calls.")
                        .font(.footnote)
                    HStack {
                        Button("Remember") { remember(hint) }.disabled(hint.isEmpty)
                        Spacer()
                        Button("Clear") { remember("") }
                    }
                    .buttonStyle(.bordered).controlSize(.large)
                    if !hintStatus.isEmpty { Text(hintStatus).font(.footnote) }
                }
                .padding(.top, 8)
            }

            Divider()
            VStack(alignment: .leading, spacing: 4) {
                Text("Audio $0.05/min or video $0.07/min, plus backend usage. Muting keeps the call running. Calls end after 10 minutes or when you leave the app.")
                    .foregroundStyle(.white.opacity(0.85))
                Link("OpenAI pricing", destination: URL(string: "https://developers.openai.com/api/docs/models/gpt-live-1.2")!)
                    .frame(minHeight: 44)
            }.font(.footnote)
        }
    }

    @ViewBuilder private var callAction: some View {
        if call.phase == .idle {
            Button {
                call.start(session: session, invite: hosted ? invite : nil, hint: hint)
                invite = ""
            } label: {
                Label("Start Live", systemImage: "mic.fill")
                    .font(.headline).frame(maxWidth: .infinity, minHeight: 42)
            }
            .buttonStyle(.borderedProminent).buttonBorderShape(.capsule)
            .foregroundStyle(.black)
            .disabled(!session.canOpenLive || !(hosted ? LiveCall.validInvite(invite) : session.canRequestLive))
        } else {
            Button(role: .destructive) { call.stop() } label: {
                Label(call.phase == .talking ? "End call" : "Cancel", systemImage: "phone.down.fill")
                    .font(.headline).frame(maxWidth: .infinity, minHeight: 42)
            }
            .buttonStyle(.borderedProminent).buttonBorderShape(.capsule)
            .tint(Color(red: 0.78, green: 0.11, blue: 0.20))
            .disabled(call.phase == .closing)
        }
    }

    private func remember(_ text: String) {
        do {
            try LiveHint.save(text)
            hint = text
            hintStatus = text.isEmpty ? "Saved hint cleared." : "Remembered on this iPhone."
        } catch { hintStatus = "Couldn’t update your saved hint." }
    }

    @ViewBuilder private var activeCall: some View {
        if call.phase == .talking {
            VStack(spacing: 6) {
                Text(call.muted ? "Microphone muted" : "Listening")
                    .font(.title2.bold()).multilineTextAlignment(.center)
                Text(call.startedAt, style: .timer).monospacedDigit().foregroundStyle(.secondary)
            }
            if let camera = call.camera {
                LivePreview(track: camera)
                    .frame(height: 230).clipShape(RoundedRectangle(cornerRadius: 22))
                    .privacySensitive()
                    .accessibilityLabel("Sharing rear camera with OpenAI")
            }
            Button { call.toggleMute() } label: {
                VStack(spacing: 18) {
                    if call.camera == nil {
                        LiveOrb(size: 146).saturation(call.muted ? 0.15 : 1)
                    }
                    Label(call.muted ? "Unmute" : "Mute", systemImage: call.muted ? "mic.slash.fill" : "mic.fill")
                        .font(.headline).foregroundStyle(.black)
                        .padding(.horizontal, 30).frame(minHeight: 52)
                        .background(call.muted ? Color.white : liveAqua, in: Capsule())
                }
                .padding(.top, call.camera == nil ? 36 : 0)
            }
            .buttonStyle(.plain)
            .accessibilityLabel(call.muted ? "Unmute microphone" : "Mute microphone")
            if call.videoAvailable {
                Button { call.toggleCamera() } label: {
                    if call.cameraPending { Label("Cancel camera", systemImage: "xmark") }
                    else if call.camera == nil { Label("Share camera", systemImage: "video") }
                    else { Label("Stop sharing camera", systemImage: "video.slash") }
                }
                .buttonStyle(.bordered).buttonBorderShape(.capsule).controlSize(.large)
            }
        } else {
            LiveOrb(size: 116).padding(.top, 42)
            ProgressView().tint(.white).controlSize(.large)
            Text(call.phase == .closing ? "Finishing call…" : "Connecting…")
        }
    }
}

private struct LiveOrb: View {
    let size: CGFloat
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @State private var floating = false

    var body: some View {
        ZStack {
            Circle()
                .fill(RadialGradient(colors: [.white.opacity(0.08), .cyan.opacity(0.23),
                                              .cyan.opacity(0.65), .white.opacity(0.85)],
                                     center: .center, startRadius: 0, endRadius: size / 2))
                .overlay(Circle().strokeBorder(.white.opacity(0.62), lineWidth: 1))
                .shadow(color: .cyan.opacity(0.32), radius: size / 6)
            Circle().trim(from: 0.58, to: 0.76)
                .stroke(.white.opacity(0.9), style: StrokeStyle(lineWidth: size * 0.04, lineCap: .round))
                .padding(size * 0.065)
            Circle().trim(from: 0.08, to: 0.25)
                .stroke(.white.opacity(0.60), style: StrokeStyle(lineWidth: size * 0.025, lineCap: .round))
                .padding(size * 0.05)
            DiveMask()
                .stroke(LinearGradient(colors: [.white, liveAqua], startPoint: .top, endPoint: .bottom),
                        style: StrokeStyle(lineWidth: size * 0.055, lineCap: .round, lineJoin: .round))
                .frame(width: size * 0.78, height: size * 0.70)
            drop(size * 0.15, x: 0.50, y: -0.31)
            drop(size * 0.08, x: 0.39, y: -0.49)
            drop(size * 0.09, x: -0.53, y: 0.14)
        }
        .frame(width: size, height: size)
        .offset(y: reduceMotion ? 0 : floating ? -2 : 2)
        .animation(reduceMotion ? nil : .easeInOut(duration: 2.2).repeatForever(autoreverses: true), value: floating)
        .onAppear { floating = true }
        .accessibilityHidden(true)
    }

    private func drop(_ diameter: CGFloat, x: CGFloat, y: CGFloat) -> some View {
        Circle().fill(LinearGradient(colors: [.white, .cyan.opacity(0.6)], startPoint: .topLeading, endPoint: .bottom))
            .overlay(Circle().stroke(.white.opacity(0.8)))
            .frame(width: diameter, height: diameter)
            .offset(x: size * x, y: size * y)
    }
}

private struct LivePreview: UIViewRepresentable {
    let track: RTCVideoTrack

    func makeUIView(context: Context) -> RTCMTLVideoView {
        let view = RTCMTLVideoView(frame: .zero)
        view.videoContentMode = .scaleAspectFill
        track.add(view)
        return view
    }

    func updateUIView(_ uiView: RTCMTLVideoView, context: Context) {}
}
