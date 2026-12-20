import SwiftUI

@MainActor struct HomePhone: View {
    @ObservedObject var session: Session
    let canControlDevice: Bool
    @State private var showDevice = false

    var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 20) {
                HStack(spacing: 12) {
                    Image(systemName: "iphone")
                        .font(.title2).foregroundStyle(Color.diveLink)
                        .frame(width: 44, height: 44)
                        .background(Color.white.opacity(0.65), in: RoundedRectangle(cornerRadius: 13))
                        .accessibilityHidden(true)
                    VStack(alignment: .leading, spacing: 3) {
                        Text("Phone").font(.title.bold()).accessibilityAddTraits(.isHeader)
                        if session.phase == .idle && !session.trusted && !session.storageError {
                            Text("To control this Mac, open Scubadive on your iPhone and tap Pair Mac.").foregroundStyle(.secondary)
                        }
                    }
                }
                if session.rememberedPairID != nil {
                    VStack(alignment: .leading, spacing: 14) {
                        Label("Scubadive Live", systemImage: "waveform").font(.headline)
                        PhoneLiveAccess(pairing: session)
                    }
                    .frame(maxWidth: .infinity, alignment: .leading)
                    .padding(20).oceanGlass()
                }
                PhoneControls(session: session, compact: false)
                if LiveIPhone.installed && canControlDevice {
                    DisclosureGroup("Developer tools") {
                        HStack(spacing: 12) {
                            Text("Let Scubadive operate a developer-enabled iPhone from this Mac.")
                                .font(.callout).fixedSize(horizontal: false, vertical: true)
                            Spacer()
                            Button("Control iPhone…") { showDevice = true }
                        }.padding(.top, 10)
                    }
                    .padding(18).oceanGlass()
                }
            }
            .frame(maxWidth: 580, alignment: .leading)
            .padding(28)
            .frame(maxWidth: .infinity)
        }
        .id(session.phase)
        .sheet(isPresented: $showDevice) { IPhoneSetup() }
        .scrollBounceBehavior(.basedOnSize)
    }
}

/// Both surfaces use the same session and approval checks. Only the layout changes.
@MainActor struct PhoneControls: View {
    @ObservedObject var session: Session
    let compact: Bool
    @FocusState private var entering: Bool
    @State private var confirmRemoval = false

    var body: some View {
        VStack(alignment: .leading, spacing: compact ? 12 : 18) {
            group {
                content
                notices
                connectionActions
            }
            if !session.dryRun && (session.phase == .paired || session.phase == .idle) {
                if compact { Divider() }
                group {
                    if !compact { Label("Mac audio", systemImage: "speaker.wave.2").font(.headline) }
                    audioControls
                }
            }
        }
        .confirmationDialog("Unpair this phone?", isPresented: $confirmRemoval) {
            Button("Unpair phone", role: .destructive) { session.unpair() }
            Button("Cancel", role: .cancel) {}
        } message: {
            Text("This ends the connection and revokes approval. To connect again, scan a new QR code.")
        }
    }

    @ViewBuilder private func group<Content: View>(@ViewBuilder content: () -> Content) -> some View {
        let stack = VStack(alignment: .leading, spacing: compact ? 10 : 14, content: content)
            .frame(maxWidth: .infinity, alignment: .leading)
        if compact { stack } else { stack.padding(20).oceanGlass() }
    }

    @ViewBuilder private var notices: some View {
        if !session.message.isEmpty {
            Text(session.message).font(.callout).fixedSize(horizontal: false, vertical: true)
        }
        if session.busy && !session.dryRun {
            if session.screen && session.phase != .paired {
                Label("Primary screen enabled", systemImage: "display").foregroundStyle(.orange)
            }
            Text("Other apps using your Mac input may hear phone audio while the mic is on.")
                .font(.caption).foregroundStyle(.secondary)
        }
    }

    @ViewBuilder private var audioControls: some View {
        if session.accessNeeded {
            Text(ControlPermission.guidance).font(.callout)
                .fixedSize(horizontal: false, vertical: true)
            Button("Open Privacy Settings…") { session.openControlSettings() }
                .buttonStyle(.borderedProminent)
        }
        InputMenu(session: session)
        HStack(spacing: 10) {
            Button(session.paused && session.phase == .paired ? "Resume phone audio" : "Restore Mac audio") {
                session.audioButton()
            }
            .disabled(session.changingAudio)
            Button("Sound settings…") {
                NSWorkspace.shared.open(URL(string: "x-apple.systempreferences:com.apple.Sound-Settings.extension")!)
            }.buttonStyle(.link)
        }
        if !session.audioNotice.isEmpty {
            Text(session.audioNotice).font(.callout).fixedSize(horizontal: false, vertical: true)
        }
    }

    @ViewBuilder private var connectionActions: some View {
        if session.trusted || session.storageError || session.phase == .paired {
            HStack(spacing: 10) {
                if session.trusted && !session.storageError && session.phase != .stopping {
                    if session.phase == .idle {
                        Button("Reconnect") { session.reconnect() }
                            .buttonStyle(.borderedProminent)
                            .disabled(session.changingAudio)
                    } else {
                        Button("Disconnect") { session.disconnect() }
                    }
                }
                Button("Unpair phone…", role: .destructive) { confirmRemoval = true }
                    .disabled(session.phase == .stopping)
            }
        } else if session.busy {
            Button("Cancel", role: .destructive) { session.stop() }.disabled(session.phase == .stopping)
        }
    }

    @ViewBuilder private var content: some View {
        switch session.phase {
        case .idle:
            if session.storageError {
                Button("Retry Keychain") { session.resumeDesktop() }
            } else if session.disconnected {
                Label("Phone disconnected", systemImage: "iphone").font(.headline)
                Text("Your phone stays paired. Reconnect here to allow access again.")
            } else if session.trusted {
                Label("Phone paired", systemImage: "iphone").font(.headline)
                Text("Reconnect to accept audio from your phone again.")
            } else {
                if session.dryRun {
                    Text("Test the embedded WebRTC connection. The Mac won’t route audio or share its display. Leave the phone mic off.")
                } else {
                    if !compact { Text("Pair a phone").font(.headline) }
                    Toggle("Control Skydive’s microphone", isOn: $session.skydive)
                    if session.skydive {
                        Text("Your phone can open and quit Skydive and switch the Mac input. Turning on the phone mic can take over an active voice session.")
                    } else {
                        Text("Select Scubadive Mic (or BlackHole 2ch) in the app where you want to hear your phone. The Mac’s default input stays unchanged.")
                    }
                    if !compact { Text("Connection").font(.subheadline.weight(.medium)) }
                    Picker("Connection", selection: $session.tailnet) {
                        Text("WebRTC").tag(false)
                        Text("Tailscale").tag(true)
                    }
                    .pickerStyle(.segmented)
                    .labelsHidden()
                    if !compact {
                        Text(session.tailnet
                            ? "Use a private HTTPS connection on the same Tailscale network."
                            : "Scan the QR with your phone camera or the Scubadive iPhone app.")
                            .foregroundStyle(.secondary).font(.callout)
                    }
                    Toggle("Remember this phone in Keychain", isOn: $session.remember)
                    Toggle("Share entire primary screen", isOn: $session.screen)
                    Text("Other apps using your Mac input may hear phone audio.")
                        .font(.caption).foregroundStyle(.secondary)
                }
                Button(session.dryRun ? "Start self-test" : "Show pairing QR") { session.start() }
                    .buttonStyle(.borderedProminent)
                    .controlSize(.large)
                    .disabled(session.changingAudio)
            }
        case .checking:
            ProgressView("Checking permissions…").controlSize(.small)
        case .waiting:
            ProgressView("Preparing connection…").controlSize(.small)
        case .scan:
            Text("Scan with your phone").font(.headline)
            if let qr = session.qr {
                Image(nsImage: qr).interpolation(.none).resizable().aspectRatio(contentMode: .fit)
                    .frame(width: compact ? 206 : 238, height: compact ? 206 : 238)
                    .padding(20)
                    .background(.white, in: RoundedRectangle(cornerRadius: 16))
                    .accessibilityLabel("Private Scubadive invitation")
                    .frame(maxWidth: .infinity)
            }
            if !session.invitation.isEmpty {
                Button { session.copyInvitation() } label: {
                    HStack(spacing: 8) {
                        Text(session.manualCode).font(.system(size: 13, weight: .medium, design: .monospaced))
                        Image(systemName: session.copied ? "checkmark" : "doc.on.doc")
                    }
                    .frame(maxWidth: .infinity, minHeight: 28)
                }
                .help(session.copied ? "Copied" : "Copy private pairing code")
            }
            Text("Keep this invitation private. It expires in two minutes.")
                .font(.callout).foregroundStyle(.secondary)
        case .approve:
            Text("Confirm your phone").font(.headline)
            Text("Enter the six digits on your phone within one minute.")
            TextField("000000", text: $session.code)
                .font(.title.monospacedDigit())
                .multilineTextAlignment(.center)
                .textFieldStyle(.roundedBorder)
                .accessibilityLabel("Six-digit pairing code")
                .focused($entering)
                .onAppear { entering = true }
                .onSubmit { session.approve() }
            Button("Approve connection") { session.approve() }
                .buttonStyle(.borderedProminent)
                .disabled(!session.validCode)
        case .confirming:
            ProgressView("Confirming phone…").controlSize(.small)
        case .paired:
            Label(session.online ? "Phone connected" : "Waiting for phone", systemImage: session.online ? "checkmark.circle.fill" : "iphone")
                .foregroundStyle(session.online ? Color.green : Color.secondary).font(.headline)
            if !session.dryRun {
                Text(session.paused ? "Phone audio paused" : session.skydive ? "Skydive via " + session.microphone : "Voice to " + session.microphone)
                Divider()
                if !compact && session.recordingDuration == 0 && session.online {
                    Text("To check your voice, run a voice test from your phone. The clip will appear here.")
                        .font(.callout).foregroundStyle(.secondary)
                }
                if session.recordingDuration > 0 {
                    HStack {
                        Button { session.playRecording() } label: {
                            Label("Play recording", systemImage: "play.fill")
                        }
                        Text(String(format: "%.1f s", session.recordingDuration)).foregroundStyle(.secondary)
                        Spacer()
                        Button("Delete") { session.deleteRecording() }
                    }
                    Text("Voice test · Deleted after 5 minutes or on disconnect.")
                        .font(.caption).foregroundStyle(.secondary)
                    Divider()
                }
                Label(session.screen ? "Sharing the entire primary screen" : "Screen sharing is off",
                      systemImage: "display")
                    .foregroundStyle(session.screen ? Color.orange : Color.secondary)
                Button {
                    session.toggleScreen()
                } label: {
                    if session.changingScreen {
                        ProgressView(session.screen ? "Stopping…" : "Checking access…")
                            .controlSize(.small)
                    } else {
                        Label(session.screen ? "Stop sharing" : "Share primary screen",
                              systemImage: session.screen ? "stop.circle" : "rectangle.on.rectangle")
                    }
                }
                .buttonStyle(.borderedProminent)
                .disabled(session.changingScreen)
                if !session.screenError.isEmpty {
                    Text(session.screenError).font(.callout).fixedSize(horizontal: false, vertical: true)
                }
                Divider()
                if session.skydive, let app = NSWorkspace.shared.urlForApplication(withBundleIdentifier: "com.openai.sky.dive") {
                    Button("Open Skydive") { NSWorkspace.shared.open(app) }
                }
            }
            Text(session.dryRun ? "Test connection established. End the session when finished." :
                session.trusted ? "Phone remembered. Unpair to revoke access." : "This connection ends when you quit Scubadive.")
        case .stopping:
            ProgressView("Ending session…").controlSize(.small)
        }
    }
}

@MainActor private struct InputMenu: View {
    @ObservedObject var session: Session
    @State private var choices: [AudioDevices.Input] = []
    @State private var current: String?

    var body: some View {
        Picker("Mac input", selection: Binding(
            get: { current },
            set: { if let uid = $0 { session.chooseInput(uid) } }
        )) {
            if current == nil { Text("Unavailable").tag(nil as String?) }
            ForEach(choices) { device in
                Text(device.name).tag(Optional(device.id))
            }
        }
        .disabled(session.changingAudio)
        .help("Switching the system input mutes phone audio. Tap the phone mic to switch automatically.")
        .task(id: session.changingAudio) {
            // Refresh while these controls are visible, including changes in Sound settings.
            repeat {
                session.checkControlAccess()
                choices = AudioDevices.inputs
                current = AudioDevices.currentInput
                do { try await Task.sleep(for: .seconds(1)) } catch { return }
            } while !Task.isCancelled
        }
    }
}
