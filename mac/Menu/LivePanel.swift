import SwiftUI

@MainActor final class LivePanel: NSObject, NSWindowDelegate {
    static let shared = LivePanel()
    private var window: NSPanel?
    private var hiddenForInput = false

    func show() {
        guard !hiddenForInput else { return }
        if window == nil {
            let panel = NSPanel(contentRect: NSRect(x: 0, y: 0, width: 580, height: 690),
                                styleMask: [.titled, .closable, .resizable, .nonactivatingPanel],
                                backing: .buffered, defer: false)
            panel.title = "Scubadive Live"
            panel.level = .floating
            panel.hidesOnDeactivate = false
            panel.isReleasedWhenClosed = false
            panel.sharingType = .none
            panel.delegate = self
            let content = NSHostingView(rootView: LivePanelView(live: LiveSession.shared))
            content.sizingOptions = []
            panel.contentView = content
            panel.contentMinSize = NSSize(width: 410, height: 420)
            if let screen = panel.screen {
                panel.setFrame(panel.constrainFrameRect(panel.frame, to: screen), display: false)
            }
            panel.center()
            window = panel
        }
        if LiveSession.shared.phase == .idle { window?.makeKeyAndOrderFront(nil) }
        else { reveal() }
    }

    func compact() {
        window?.makeFirstResponder(nil)
        window?.orderOut(nil)
    }

    func reveal() {
        if !hiddenForInput { window?.orderFrontRegardless() }
    }

    // A nonactivating panel can remain key even when another app is active.
    // Order it out so it cannot receive a click or typed text.
    func hideForInput() {
        hiddenForInput = true
        window?.makeFirstResponder(nil)
        window?.orderOut(nil)
    }

    func restore() {
        hiddenForInput = false
        if LiveSession.shared.review != nil { reveal() }
    }

    func windowWillClose(_ notification: Notification) {
        Session.shared.liveAuthorization?.cancel()
        LiveSession.shared.stop()
        window = nil
    }

    func dismiss() {
        window?.close()
        LiveSession.shared.finish()
    }
}

private struct LivePanelView: View {
    @ObservedObject var live: LiveSession
    @ObservedObject private var pairing = Session.shared
    @State private var key = ""
    @State private var useSaved = false
    @State private var keyStatus = ""
    @State private var confirmForget = false

    private func localKey() -> String? {
        keyStatus = ""
        let token: String
        if useSaved {
            guard let saved = try? LiveKeychain.load() else {
                keyStatus = "Keychain item unavailable. Check access or enter a key."
                return nil
            }
            token = saved
        } else {
            token = key.trimmingCharacters(in: .whitespacesAndNewlines)
        }
        guard !token.isEmpty, token.utf8.count <= 1024, token.utf8.allSatisfy({ (33...126).contains($0) }) else {
            keyStatus = "Check your OpenAI API key."
            return nil
        }
        key = ""
        return token
    }

    private var credentials: some View {
        VStack(alignment: .leading, spacing: 10) {
            Toggle("Use key saved in Keychain", isOn: $useSaved)
                .onChange(of: useSaved) { _, _ in key = "" }
            if useSaved {
                Button("Forget saved key", role: .destructive) { confirmForget = true }
                    .confirmationDialog("Remove Scubadive’s API key from this Mac?", isPresented: $confirmForget) {
                        Button("Forget key", role: .destructive) {
                            do {
                                try LiveKeychain.forget()
                                pairing.liveAuthorization?.cancel()
                                useSaved = false
                                keyStatus = "Saved key removed."
                            } catch { keyStatus = "Couldn’t remove the saved key." }
                        }
                    }
            } else {
                SecureField("OpenAI API key", text: $key)
                    .textFieldStyle(.roundedBorder).controlSize(.large).privacySensitive()
                HStack {
                    Button("Save in Keychain") {
                        guard let token = localKey() else { return }
                        do {
                            try LiveKeychain.save(token)
                            useSaved = true
                            keyStatus = "Saved on this Mac."
                        } catch { keyStatus = "Couldn’t save. Check Keychain access or forget the existing key first." }
                    }.disabled(key.isEmpty)
                    Text("Optional. Unsaved keys last one request.").font(.caption).foregroundStyle(.secondary)
                }
            }
            if !keyStatus.isEmpty { Text(keyStatus).font(.callout) }
            if let grant = pairing.liveAuthorization {
                PhonePermission(grant: grant, disabled: !useSaved && key.isEmpty) {
                    if let token = localKey() { grant.arm(token) }
                }
            } else {
                Text("For iPhone Live, connect your phone through WebRTC in the dive mask menu.").font(.callout)
            }
        }
    }

    @State private var showingMemory = false

    var body: some View {
        VStack(alignment: .leading, spacing: 16) {
            HStack {
                Image(nsImage: DiveMask.paired).renderingMode(.template).foregroundStyle(.mint)
                Text("Scubadive Live").font(.title2.bold())
                Spacer()
                if live.phase == .talking { Text(live.since, style: .timer).monospacedDigit() }
            }
            if live.phase == .idle {
                ScrollView {
                    VStack(alignment: .leading, spacing: 16) {
                        Text("GPT-Live 1.2").font(.headline)
                        credentials
                        Divider()
                        Text("Start on this Mac").font(.headline)
                        Text("Talk, make lists, draw or ask to open your browser. Your microphone goes to OpenAI for up to 10 minutes.")
                            .font(.callout).foregroundStyle(.secondary)
                        Toggle("Share primary screen and allow actions", isOn: $live.allowDesktop)
                        if live.allowDesktop {
                            Text("OpenAI receives live video and snapshots. Hide sensitive content. Review each input request before it runs.")
                                .font(.callout).foregroundStyle(.orange)
                        }
                        Toggle("Browse in a separate Scubadive window", isOn: $live.allowBrowsing)
                        if live.allowBrowsing {
                            Text("Approve each requested website. Visible page text can be sent to OpenAI. Use public pages only.")
                                .font(.callout).foregroundStyle(.secondary)
                        }
                        Toggle("Use remembered locations", isOn: $live.allowMemory)
                        if live.allowMemory {
                            Button("Review saved hints (\(live.memory.notes.count))") { showingMemory = true }
                            Text("Say “Remember where my reports are.” Review before saving. Only matches are sent to OpenAI.")
                                .font(.caption).foregroundStyle(.secondary)
                        }
                        Spacer(minLength: 0)
                        Text(live.allowDesktop ? "$0.07/min + delegated usage" : "$0.05/min + delegated usage")
                            .font(.callout).foregroundStyle(.secondary)
                        Button {
                            guard let token = localKey() else { return }
                            pairing.liveAuthorization?.cancel()
                            live.start(key: token)
                        } label: {
                            Label("Start Live", systemImage: "waveform").frame(maxWidth: .infinity)
                        }
                        .buttonStyle(.borderedProminent).controlSize(.large).disabled(!useSaved && key.isEmpty)
                    }
                    .frame(maxWidth: .infinity, alignment: .leading)
                }
            } else {
                if live.allowDesktop {
                    Label("Primary screen · Actions require approval", systemImage: "display")
                        .foregroundStyle(.orange)
                }
                if let request = live.review {
                    Text(request.title).font(.headline)
                    ScrollView {
                        VStack(alignment: .leading, spacing: 12) {
                            if let preview = request.preview {
                                Image(nsImage: preview.image)
                                    .resizable().scaledToFit()
                                    .overlay { ActionMarkers(points: preview.points) }
                                    .frame(maxHeight: 360)
                                    .accessibilityLabel("Screen snapshot. Targets are listed below.")
                                    .privacySensitive()
                            }
                            Text(verbatim: request.detail)
                                .monospaced().fixedSize(horizontal: false, vertical: true)
                        }
                        .frame(maxWidth: .infinity, alignment: .leading)
                    }
                    .id(request.id)
                    HStack {
                        Button("Decline") { live.decide(request.id, allow: false) }
                        Spacer()
                        if let expires = request.preview?.expires {
                            TimelineView(.periodic(from: .now, by: 0.25)) { _ in
                                let remaining = ContinuousClock.now.duration(to: expires)
                                HStack {
                                    Text("\(max(0, remaining.components.seconds + 1))s left")
                                        .foregroundStyle(.secondary).monospacedDigit()
                                    Button(request.approve) { live.decide(request.id, allow: true) }
                                        .buttonStyle(.borderedProminent)
                                        .disabled(remaining <= .zero)
                                }
                            }
                        } else {
                            Button(request.approve) { live.decide(request.id, allow: true) }
                                .buttonStyle(.borderedProminent)
                        }
                    }
                } else {
                    ScrollView {
                        VStack(alignment: .leading, spacing: 12) {
                            if !live.heard.isEmpty { Text(verbatim: live.heard).foregroundStyle(.secondary) }
                            Text(verbatim: live.spoken).font(.title3)
                        }.frame(maxWidth: .infinity, alignment: .leading)
                    }
                }
                HStack {
                    if live.phase == .talking {
                        Button(live.muted ? "Unmute" : "Mute") { live.toggleMute() }
                            .disabled(live.changingMic)
                    }
                    Spacer()
                    Button("End Live", role: .destructive) { live.stop() }
                        .disabled(live.phase == .closing)
                }.controlSize(.large)
            }
            if !live.status.isEmpty {
                Text(live.status).font(.callout).lineLimit(3).fixedSize(horizontal: false, vertical: true)
            }
        }
        .padding(22)
        .frame(maxWidth: .infinity, maxHeight: .infinity)
        .sheet(isPresented: $showingMemory) {
            VStack(alignment: .leading, spacing: 12) {
                Text("Remembered on this Mac").font(.headline)
                if live.memory.notes.isEmpty { Text("No hints saved yet.") }
                List(live.memory.notes, id: \.self) { note in
                    HStack {
                        Text(verbatim: note)
                        Spacer()
                        Button("Forget") { live.forget(note) }
                    }
                }
                Button("Done") { showingMemory = false }
            }.padding().frame(width: 360, height: 320)
        }
    }
}

// Keep the dot on the true target. Offset and separate the badges so that
// actions at the same coordinate can all be identified.
private struct ActionMarkers: View {
    let points: [CGPoint?]

    var body: some View {
        Canvas { context, size in
            var badges: [CGPoint] = []
            for (index, point) in points.enumerated() {
                guard let point else { continue }
                let target = CGPoint(x: point.x * size.width, y: point.y * size.height)
                let badge = position(for: target, in: size, avoiding: badges)
                badges.append(badge)
                var line = Path()
                line.move(to: target)
                line.addLine(to: badge)
                context.stroke(line, with: .color(.black), lineWidth: 3)
                context.stroke(line, with: .color(.yellow), lineWidth: 1.5)
                for (center, radius) in [(target, CGFloat(3)), (badge, CGFloat(10))] {
                    let circle = Path(ellipseIn: CGRect(x: center.x - radius, y: center.y - radius,
                                                       width: 2 * radius, height: 2 * radius))
                    context.fill(circle, with: .color(.yellow))
                    context.stroke(circle, with: .color(.black), lineWidth: 1.5)
                }
                let number = Text(String(index + 1)).font(.system(size: 12, weight: .bold)).foregroundColor(.black)
                context.draw(number, at: badge)
            }
        }
        .accessibilityHidden(true)
    }

    private func position(for target: CGPoint, in size: CGSize, avoiding others: [CGPoint]) -> CGPoint {
        for radius in [CGFloat(24), 48, 72, 96] {
            for step in 0..<12 {
                let angle = CGFloat(step) * .pi / 6
                let x = min(size.width - 11, max(11, target.x + radius * cos(angle)))
                let y = min(size.height - 11, max(11, target.y - radius * sin(angle)))
                if hypot(x - target.x, y - target.y) > 15,
                   others.allSatisfy({ hypot(x - $0.x, y - $0.y) >= 23 }) {
                    return CGPoint(x: x, y: y)
                }
            }
        }
        return target
    }
}

private struct PhonePermission: View {
    @ObservedObject var grant: PhoneLive
    let disabled: Bool
    let authorize: () -> Void
    var body: some View {
        VStack(alignment: .leading, spacing: 8) {
            Divider()
            Text("Start on your paired phone").font(.headline)
            Text("Your project pays for voice ($0.05/min), optional camera ($0.07/min) and delegated work. Your key stays on this Mac. Keep this panel open until the call starts.")
                .font(.callout).foregroundStyle(.secondary)
            if grant.armed {
                Button("Cancel phone authorization") { grant.cancel() }
            } else {
                Button("Allow one phone call", action: authorize).disabled(disabled || grant.requesting)
            }
            if !grant.status.isEmpty { Text(grant.status).font(.callout) }
        }
    }
}
