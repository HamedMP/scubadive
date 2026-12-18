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

    var body: some View {
        NavigationStack {
            ScrollView {
                VStack(spacing: 22) {
                    if call.phase == .idle {
                        settings
                    } else {
                        activeCall
                    }
                    if !call.notice.isEmpty {
                        Text(call.notice).font(.callout).multilineTextAlignment(.center)
                    }
                }
                .padding(24)
                .frame(maxWidth: 560)
                .frame(maxWidth: .infinity)
            }
            .background(LinearGradient(colors: [Color(red: 0, green: 0.30, blue: 0.38),
                                                Color(red: 0, green: 0.10, blue: 0.18)],
                                       startPoint: .top, endPoint: .bottom).ignoresSafeArea())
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
        .tint(.mint)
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

    private var settings: some View {
        VStack(alignment: .leading, spacing: 16) {
            Image(systemName: "waveform").font(.largeTitle).foregroundStyle(.mint)
            Text("Talk to GPT-Live").font(.largeTitle.bold())
            Picker("Call host", selection: $hosted) {
                Text("Paired Mac").tag(false)
                Text("Hosted preview").tag(true)
            }
            .pickerStyle(.segmented)
            .onChange(of: hosted) { _, _ in invite = "" }

            if hosted {
                Text("Scubadive receives your connection details and optional hint to set up the call with OpenAI. The preview host pays for usage.")
                SecureField("One-use Scubadive invite", text: $invite)
                    .textInputAutocapitalization(.never).autocorrectionDisabled()
                    .keyboardType(.asciiCapable).privacySensitive()
                    .padding(14).background(.black.opacity(0.25), in: RoundedRectangle(cornerRadius: 14))
                Text("Use a short-lived 64-character invite from your host. It clears when you start.")
                    .font(.footnote)
            } else if session.canRequestLive {
                Text("Approve one phone call in Live on your Mac. Your Mac receives connection details and your optional hint. Its OpenAI project pays for the call.")
            } else {
                Text("Pair with the current Scubadive Mac menu app using website pairing, stay connected and mute the laptop feed. Private HTTPS and Tailscale don’t support Live setup.")
            }
            Text("Voice and optional camera video go directly to OpenAI. Live can’t control your Mac.")
                .font(.footnote)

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
                    .buttonStyle(.bordered)
                    if !hintStatus.isEmpty { Text(hintStatus).font(.footnote) }
                }
                .padding(.top, 8)
            }

            Link("OpenAI pricing", destination: URL(string: "https://developers.openai.com/api/docs/models/gpt-live-1.2")!)
            Text("Audio $0.05/min or $0.07/min while sharing video, plus backend usage. Muting keeps the call running. Calls stop after 10 minutes or when you leave the app.")
                .font(.footnote)
            Button {
                call.start(session: session, invite: hosted ? invite : nil, hint: hint)
                invite = ""
            } label: {
                Label("Start Live", systemImage: "mic.fill")
                    .font(.headline).frame(maxWidth: .infinity, minHeight: 44)
            }
            .buttonStyle(.borderedProminent).buttonBorderShape(.capsule)
            .foregroundStyle(.black)
            .disabled(!session.canOpenLive || !(hosted ? LiveCall.validInvite(invite) : session.canRequestLive))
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
            Text(call.startedAt, style: .timer).monospacedDigit().font(.headline)
            if let camera = call.camera {
                LivePreview(track: camera)
                    .frame(height: 230).clipShape(RoundedRectangle(cornerRadius: 18))
                    .privacySensitive()
                    .accessibilityLabel("Sharing rear camera with OpenAI")
            }
            Button { call.toggleMute() } label: {
                VStack(spacing: 14) {
                    Image(systemName: call.muted ? "mic.slash.fill" : "mic.fill")
                        .font(.system(size: 44)).foregroundStyle(.black)
                        .frame(width: 112, height: 112)
                        .background(call.muted ? Color.white : Color.mint, in: Circle())
                    Text(call.muted ? "Unmute" : "Mute").font(.headline).foregroundStyle(.white)
                }
            }
            .accessibilityLabel(call.muted ? "Unmute microphone" : "Mute microphone")
            if call.videoAvailable {
                Button { call.toggleCamera() } label: {
                    if call.cameraPending { Label("Cancel camera", systemImage: "xmark") }
                    else if call.camera == nil { Label("Share camera", systemImage: "video") }
                    else { Label("Stop sharing camera", systemImage: "video.slash") }
                }
                .buttonStyle(.bordered).controlSize(.large)
            }
        } else {
            ProgressView().tint(.white).controlSize(.large)
            Text(call.phase == .closing ? "Finishing call…" : "Connecting…")
        }
        Button(role: .destructive) { call.stop() } label: {
            Label(call.phase == .talking ? "End call" : "Cancel", systemImage: "phone.down.fill")
                .font(.headline).frame(maxWidth: .infinity, minHeight: 44)
        }
        .buttonStyle(.borderedProminent).tint(.red).buttonBorderShape(.capsule)
        .disabled(call.phase == .closing)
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
