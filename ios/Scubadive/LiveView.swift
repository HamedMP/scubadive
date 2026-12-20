import AVFoundation
import ClerkKit
import ClerkKitUI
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

private let liveAqua = deep

struct LiveView: View {
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @StateObject private var call = LiveCall()
    @ObservedObject var session: Session
    @AppStorage("live.requestHandsFree") private var handsFree = false
    private enum Source { case mac, camera, preview }
    @State private var source: Source = .mac
    private var hosted: Bool { source == .preview }
    @State private var screenPosition = ScreenPosition()
    @State private var previewPosition = ScreenPosition()
    @State private var invite = ""
    @State private var details = false
    @AppStorage("live.talkAndRead") private var talkAndRead = false
    @AppStorage("live.showTranscript") private var showTranscript = true
    @AppStorage("live.showCanvas") private var showCanvas = true
    @State private var hint = LiveHint.load()
    @State private var hintStatus = ""
    @Environment(\.scenePhase) private var phase

    var body: some View {
        NavigationStack {
            GeometryReader { proxy in
                let compact = proxy.size.height < 670
                ScrollViewReader { reader in
                    ScrollView {
                        VStack(spacing: compact ? 12 : 18) {
                            if call.phase == .idle {
                                settings(compact: compact)
                            } else {
                                activeCall
                                if !call.notice.isEmpty { notice }
                            }
                        }
                        .animation(reduceMotion || phase != .active ? nil : .easeOut(duration: 0.18), value: call.phase)
                        .animation(reduceMotion ? nil : .smooth(duration: 0.2), value: source)
                        .padding(.horizontal, 22).padding(.vertical, 16)
                        .frame(maxWidth: 540)
                        .frame(maxWidth: .infinity, minHeight: proxy.size.height)
                    }
                    .scrollBounceBehavior(.basedOnSize)
                    .scrollDismissesKeyboard(.interactively)
                    .onChange(of: call.review?.nonce) { _, nonce in
                        if let nonce { reader.scrollTo(nonce, anchor: .top) }
                    }
                }
            }
            .safeAreaInset(edge: .bottom, spacing: 0) {
                if call.phase != .idle {
                    callControls
                        .frame(maxWidth: 496)
                        .padding(.horizontal, 22).padding(.vertical, 12)
                        .frame(maxWidth: .infinity)
                        .background(.ultraThinMaterial)
                }
            }
            .background { DiveSea() }
            .foregroundStyle(deep)
            .navigationTitle("Scubadive Live")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                if call.phase == .idle {
                    ToolbarItem(placement: .topBarTrailing) {
                        Button { details = true } label: {
                            Image(systemName: "slider.horizontal.3")
                        }
                        .accessibilityLabel("Live settings")
                    }
                } else if call.phase == .talking && (call.controlsMac || !talkAndRead) {
                    ToolbarItem(placement: .topBarTrailing) {
                        Menu {
                            if !talkAndRead { Toggle("Transcript", isOn: $showTranscript) }
                            if call.controlsMac { Toggle("Canvas", isOn: $showCanvas) }
                        } label: {
                            Image(systemName: "ellipsis.circle")
                        }
                        .accessibilityLabel("Call display options")
                    }
                }
            }
            .sheet(isPresented: $details) { options }
        }
        .fontDesign(.rounded)
        .preferredColorScheme(.light)
        .tint(liveAqua)
        .onChange(of: talkAndRead, initial: true) { _, value in call.setTalkAndRead(value) }
        .onChange(of: phase) { _, value in
            if value == .background {
                invite = ""
                call.stop(immediate: true)
            } else if value == .inactive {
                if call.controlsMac && call.phase == .talking { call.stop(immediate: true) }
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

    private var notice: some View {
        Label(call.notice, systemImage: "info.circle.fill")
            .font(.callout).multilineTextAlignment(.leading)
            .padding(12).background(.white, in: RoundedRectangle(cornerRadius: 14))
            .accessibilityElement(children: .combine)
    }

    private func settings(compact: Bool) -> some View {
        VStack(spacing: compact ? 12 : 20) {
            Spacer(minLength: 4)
            LiveAvatar(size: compact ? 76 : 108)
            Text("What can I help with?")
                .font(.custom("BricolageGrotesque-96ptExtraBold", size: 35, relativeTo: .largeTitle)).tracking(-1.3)
                .accessibilityAddTraits(.isHeader)
            if hosted {
                SecureField("One-use Scubadive invite", text: $invite)
                    .textInputAutocapitalization(.never).autocorrectionDisabled()
                    .keyboardType(.asciiCapable).privacySensitive()
                    .padding(14).background(.white, in: RoundedRectangle(cornerRadius: 14))
                Text("Use a short-lived 64-character invite. Scubadive receives setup details and your optional hint. The host pays for this call.")
                    .font(.callout)
            } else if session.hasMacPairing {
                Label(session.canRequestLive ? "Mac connected" : "Start Live will reconnect to your Mac",
                      systemImage: session.canRequestLive ? "checkmark.circle.fill" : "arrow.clockwise")
                    .font(.subheadline.weight(.medium)).foregroundStyle(liveAqua)
            } else if session.phase == .idle {
                Text("Pair your Mac to talk with Scubadive or read its replies.")
                    .font(.body.weight(.medium)).padding(20)
                    .background(.white, in: RoundedRectangle(cornerRadius: 24))
                    .shadow(color: deep.opacity(0.12), radius: 12, y: 7)
            } else {
                Text("Live needs WebRTC pairing. Open Skydive to manage your private HTTPS connection.")
            }

            if source == .mac && session.hasMacPairing {
                Picker("Mac actions", selection: $handsFree) {
                    Text("Ask every time").tag(false)
                    Text("Hands-free").tag(true)
                }
                .pickerStyle(.segmented)
                Text(handsFree
                     ? "Enable Hands-free once in Scubadive → Phone on your Mac to click and type without review."
                     : "Review Mac actions here before they run.")
                    .font(.callout)
            } else if source == .camera && session.hasMacPairing {
                Text("Open **Phone camera calls** in Scubadive Settings → Live on your Mac. Allow one call to share your camera without controlling your Mac.")
                    .font(.callout)
            }
            if hosted || session.hasMacPairing {
                Picker("Live mode", selection: $talkAndRead) {
                    Text("Voice").tag(false)
                    Text("Talk & read").tag(true)
                }
                .pickerStyle(.segmented)
                .accessibilityHint("Talk & read keeps your microphone on and shows only written replies.")
            }
            if !call.notice.isEmpty { notice }
            if !hint.isEmpty {
                Button { details = true } label: {
                    Label("Sharing a hint with the host and OpenAI", systemImage: "bookmark.fill")
                        .font(.footnote).frame(minHeight: 44)
                }
            }
            if hosted || session.hasMacPairing {
                Button {
                    call.start(session: session, invite: hosted ? invite : nil, hint: hint, mac: source == .mac, handsFree: handsFree)
                    invite = ""
                } label: {
                    Label(source == .mac ? "Start Live" : "Start camera call", systemImage: "mic.fill")
                        .font(.headline).frame(maxWidth: .infinity, minHeight: 44)
                }
                .buttonStyle(.borderedProminent).buttonBorderShape(.capsule)
                .foregroundStyle(Color.white)
                .disabled(!session.canOpenLive || !(hosted ? LiveCall.validInvite(invite) : session.canStartMacLive))
                Text(source == .mac
                     ? "OpenAI receives your voice, Mac screen and snapshots. Muting keeps video and billing active."
                     : hosted ? "Your voice and optional camera video go directly to OpenAI."
                     : "Your Mac’s project pays for voice and optional video sent to OpenAI.")
                    .font(.footnote).foregroundStyle(deep.opacity(0.9))
            } else if session.phase == .idle {
                Button { session.openPhone(pairForLive: true) } label: {
                    Label("Pair Mac", systemImage: "qrcode.viewfinder")
                        .font(.headline).frame(maxWidth: .infinity, minHeight: 56)
                        .foregroundStyle(.white).background(deep, in: Capsule())
                }
                .buttonStyle(.borderedProminent).buttonBorderShape(.capsule).foregroundStyle(Color.white)
            }

            Menu {
                Button("Control my Mac") { source = .mac; invite = "" }
                Button("Phone camera call") { source = .camera; invite = "" }
                Button("Use a preview invite") { source = .preview; invite = "" }
            } label: {
                Label(source == .mac ? "Other ways to call" : hosted ? "Hosted preview" : "Phone camera",
                      systemImage: "chevron.down")
                    .font(.subheadline.weight(.medium)).frame(minHeight: 44)
            }
            Spacer(minLength: 4)
            Button { session.openPhone() } label: {
                Label("Phone microphone", systemImage: "macbook.and.iphone")
                    .font(.headline).frame(maxWidth: .infinity, minHeight: 40)
            }
            .buttonStyle(.borderedProminent).tint(.white).foregroundStyle(deep).buttonBorderShape(.capsule)
            .accessibilityHint("Use your iPhone as a laptop microphone and manage pairing.")
        }
        .multilineTextAlignment(.center)
        .frame(maxWidth: 396)
    }

    private var options: some View {
        NavigationStack {
            Form {
                LiveAccountSection()
                Section {
                    Toggle("Transcript in voice mode", isOn: $showTranscript)
                    Toggle("Canvas", isOn: $showCanvas)
                } header: {
                    Text("Call display")
                } footer: {
                    Text("Talk & read always shows written replies and hides your speech. Replies and Canvas clear from this phone when the call ends.")
                }
                Section("Calls") {
                    Text("Keep your Mac unlocked. Pair over WebRTC and remember the phone. In Scubadive Settings, save your OpenAI API key and enable **Allow Live from a trusted phone**.")
                    Text("Allow screen recording and device control when macOS asks. Hide sensitive content before starting. To skip action reviews, open Phone in Scubadive on your Mac, enable Allow Hands-free from this phone, then choose Hands-free on iPhone. Choose Ask every time to restore reviews.")
                    Text("Audio $0.05/min or video $0.07/min, plus backend usage. Muting keeps the call running. Mac control uses your Mac’s call timer. Camera calls and preview invites stop after 10 minutes. Leaving the app ends any call.")
                    Link("OpenAI pricing", destination: URL(string: "https://developers.openai.com/api/docs/models/gpt-live-1.2")!)
                }
                Section("Memory") {
                    DisclosureGroup("Where things are (optional)") {
                        VStack(alignment: .leading, spacing: 10) {
                            TextField("Reports in Numbers → Recents. Keys on the counter.", text: $hint, axis: .vertical)
                                .lineLimit(1...4).privacySensitive()
                                .padding(12).background(.white, in: RoundedRectangle(cornerRadius: 12))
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
                }
                Section {
                    Link("Privacy", destination: URL(string: "https://scubadive.dev/privacy")!)
                    Link("Help", destination: URL(string: "https://scubadive.dev/support")!)
                }
            }
            .navigationTitle("Live settings")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar { Button("Done") { details = false } }
        }
        .tint(liveAqua)
    }

    // Keep mute and stop reachable while scrolling a long action review.
    private var callControls: some View {
        HStack(spacing: 12) {
            if call.phase == .talking {
                Button { call.toggleMute() } label: {
                    controlLabel(call.muted ? "Unmute" : "Mute", icon: call.muted ? "mic.slash.fill" : "mic.fill")
                        .foregroundStyle(call.muted ? deep : Color.white)
                        .background(call.muted ? Color.white : liveAqua, in: Capsule())
                }
                .accessibilityLabel(call.muted ? "Unmute microphone" : "Mute microphone")
                .accessibilityHint(call.controlsMac || call.camera != nil ? "Video continues while muted." : "")
                Button { talkAndRead.toggle() } label: {
                    Image(systemName: talkAndRead ? "speaker.slash.fill" : "speaker.wave.2.fill")
                        .font(.headline)
                        .frame(width: 52, height: 52)
                        .foregroundStyle(talkAndRead ? .white : deep)
                        .background(talkAndRead ? deep : .white, in: Circle())
                        .contentShape(Circle())
                }
                .accessibilityLabel(talkAndRead ? "Unmute spoken replies" : "Mute spoken replies")
                .accessibilityValue(talkAndRead ? "Talk and read" : "Voice")
                .accessibilityHint("Keeps your microphone unchanged.")
            }
            let title = call.phase == .talking ? "End call" : call.phase == .closing ? "Ending…" : "Cancel"
            Button(role: .destructive) { call.stop() } label: {
                controlLabel(title, icon: "phone.down.fill")
                    .foregroundStyle(.white)
                    .background(Color(red: 0.78, green: 0.11, blue: 0.20), in: Capsule())
            }
            .accessibilityLabel(title)
            .disabled(call.phase == .closing)
        }
        .buttonStyle(DivePressStyle())
    }

    private func controlLabel(_ title: String, icon: String) -> some View {
        ViewThatFits(in: .horizontal) {
            Label(title, systemImage: icon).fixedSize()
            Text(title).fixedSize()
            Image(systemName: icon)
        }
        .font(.headline)
        .padding(.horizontal, 12).frame(maxWidth: .infinity, minHeight: 52)
        .contentShape(Capsule())
    }

    private func remember(_ text: String) {
        do {
            try LiveHint.save(text)
            hint = text
            hintStatus = text.isEmpty ? "Saved hint cleared." : "Remembered on this iPhone."
        } catch { hintStatus = "Couldn’t update your saved hint." }
    }

    private var macScreen: some View {
        VStack(spacing: 8) {
            if let workspace = call.workspace {
                Button { call.switchWorkspace() } label: {
                    Label(call.switchingScreen ? "Switching…" : workspace.away ? "Resume Mac sharing" : "Give it a screen",
                          systemImage: workspace.away ? "display" : "rectangle.on.rectangle")
                }.buttonStyle(.bordered).tint(liveAqua)
                    .disabled(call.switchingScreen || !workspace.canSwitch || call.review != nil)
            }
            if call.workspace?.away == true {
                Label("Mac video and input paused", systemImage: "rectangle.on.rectangle")
                    .font(.subheadline.bold()).foregroundStyle(liveAqua)
                Text("Live can still use Canvas and connected lookups.").font(.caption).foregroundStyle(.secondary)
            } else if !call.switchingScreen {
                Label("Sharing Mac screen with OpenAI", systemImage: "display")
                    .font(.subheadline.bold()).foregroundStyle(liveAqua)
                if let frame = call.frame, phase == .active {
                    ScreenView(frame: frame, position: screenPosition)
                        .aspectRatio(frame.size.width / max(frame.size.height, 1), contentMode: .fit)
                        .frame(maxHeight: 288).clipShape(RoundedRectangle(cornerRadius: 14))
                        .privacySensitive()
                } else {
                    ProgressView("Waiting for Mac screen…").frame(minHeight: 130)
                }
            }
        }
    }

    private func approval(_ request: LiveCall.Review) -> some View {
        let shape = RoundedRectangle(cornerRadius: 19, style: .continuous)
        let parts = request.text.split(separator: "\n", maxSplits: 1, omittingEmptySubsequences: false)
        return VStack(alignment: .leading, spacing: 10) {
            Text(verbatim: String(parts[0])).font(.headline).accessibilityAddTraits(.isHeader)
            if request.preview {
                Color.black.aspectRatio(16 / 10, contentMode: .fit)
                    .overlay {
                        if let preview = call.preview, phase == .active {
                            ScreenView(frame: preview, position: previewPosition)
                                .accessibilityLabel("Action preview")
                        } else {
                            ProgressView("Loading action preview…")
                        }
                    }
                    .clipShape(RoundedRectangle(cornerRadius: 12))
                Text("Pinch to zoom").font(.caption).foregroundStyle(.secondary)
            }
            if parts.count > 1 {
                Text(verbatim: String(parts[1])).font(.subheadline)
                    .foregroundStyle(.white.opacity(0.84)).lineSpacing(2)
                    .fixedSize(horizontal: false, vertical: true)
            }
            ViewThatFits(in: .horizontal) {
                HStack(spacing: 8) { decisions(request) }.fixedSize(horizontal: true, vertical: false)
                VStack(spacing: 8) { decisions(request) }
            }
            .frame(maxWidth: .infinity, alignment: .trailing)
            .disabled(call.deciding || phase != .active)
        }
        .padding(16)
        .foregroundStyle(.white)
        .background(deep, in: shape)
        .background(.ultraThinMaterial, in: shape)
        .overlay(shape.strokeBorder(.white.opacity(0.24)))
        .privacySensitive().id(request.nonce)
        .onDisappear { previewPosition = ScreenPosition() }
    }

    @ViewBuilder private func decisions(_ request: LiveCall.Review) -> some View {
        let ready = request.canApprove(hasPreview: call.preview != nil)
        Button { call.decide(request, allow: false) } label: {
            Text("Decline").font(.subheadline.weight(.semibold))
                .padding(.horizontal, 16).frame(minHeight: 44)
                .background(.white.opacity(0.12), in: Capsule())
        }
        .buttonStyle(DivePressStyle())
        Button { call.decide(request, allow: true) } label: {
            Text(verbatim: request.actionLabel).font(.subheadline.weight(.semibold))
                .padding(.horizontal, 16).frame(minHeight: 44)
                .foregroundStyle(Color(red: 0.03, green: 0.12, blue: 0.17))
                .background(Color(red: 1, green: 0.83, blue: 0.23), in: Capsule())
        }
        .buttonStyle(DivePressStyle())
        .disabled(!ready)
        .opacity(ready ? 1 : 0.5)
    }

    @ViewBuilder private var activeCall: some View {
        if call.phase == .talking {
            VStack(spacing: 6) {
                Text(call.muted ? "Microphone muted" : "Listening")
                    .font(.title2.bold()).multilineTextAlignment(.center)
                HStack(spacing: 8) {
                    Text(call.startedAt, style: .timer).monospacedDigit()
                    if call.controlsMac {
                        Text("·")
                        Text(call.workspace?.away == true ? "Separate workspace" : call.handsFree ? "Hands-free" : "Ask every time")
                    }
                }.font(.subheadline).foregroundStyle(.secondary)
            }
            if let request = call.review, call.controlsMac { approval(request) }
            if phase == .active, talkAndRead, !call.transcript.visibleTurns(repliesOnly: true).isEmpty {
                TranscriptCard(transcript: call.transcript, repliesOnly: true)
            }
            if call.controlsMac {
                if call.review?.preview != true { macScreen }
                else { Text("Mac screen sharing continues").font(.caption).foregroundStyle(.secondary) }
            }
            if phase == .active {
                if !talkAndRead && showTranscript && !call.transcript.turns.isEmpty {
                    TranscriptCard(transcript: call.transcript)
                }
                if showCanvas, let canvas = call.canvas {
                    PhoneCanvasCard(page: canvas)
                }
            }
            if let camera = call.camera {
                LivePreview(track: camera)
                    .frame(height: 230).clipShape(RoundedRectangle(cornerRadius: 22))
                    .privacySensitive()
                    .accessibilityLabel("Sharing rear camera with OpenAI")
            }
            if !call.controlsMac && call.camera == nil {
                Button { call.toggleMute() } label: {
                    Circle().fill(.clear).frame(width: 146, height: 146)
                        .overlay { LiveAvatar(size: 146).saturation(call.muted ? 0.15 : 1) }
                        .contentShape(RoundedRectangle(cornerRadius: 34))
                }
                .buttonStyle(DivePressStyle())
                .accessibilityHidden(true) // Same action as the pinned microphone control.
            }
            if call.videoAvailable {
                Button { call.toggleCamera() } label: {
                    if call.cameraPending { Label("Cancel camera", systemImage: "xmark") }
                    else if call.camera == nil { Label("Share camera", systemImage: "video") }
                    else { Label("Stop sharing camera", systemImage: "video.slash") }
                }
                .buttonStyle(.bordered).buttonBorderShape(.capsule).controlSize(.large)
            }
        } else {
            LiveAvatar(size: 116).padding(.top, 42)
            ProgressView().tint(deep).controlSize(.large)
            Text(call.phase == .closing ? "Finishing call…" : call.phase == .reconnecting ? "Connecting to your Mac…" : "Connecting…")
        }
    }
}

private struct LiveAvatar: View {
    let size: CGFloat
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    var body: some View {
        let avatar = ScubadiveAvatar(size: size).allowsHitTesting(false)
        if reduceMotion {
            avatar
        } else {
            avatar.phaseAnimator([false, true]) { image, raised in
                image.offset(y: raised ? -3 : 3)
            } animation: { _ in .easeInOut(duration: 2.2) }
        }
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

private struct LiveAccountSection: View {
    @Environment(Clerk.self) private var clerk: Clerk?
    @State private var authenticating = false

    var body: some View {
        if let clerk {
            Section {
                if clerk.user != nil {
                    HStack {
                        Text("Signed in")
                        Spacer()
                        UserButton()
                            .accessibilityLabel("Manage account")
                    }
                } else {
                    Button {
                        authenticating = true
                    } label: {
                        Label("Sign in or create an account", systemImage: "person.crop.circle")
                    }
                }
            } header: {
                Text("Scubadive account")
            } footer: {
                Text("Signing in is optional. Pairing and Live calls work without an account.")
            }
            .sheet(isPresented: $authenticating) {
                AuthView()
            }
        }
    }
}
