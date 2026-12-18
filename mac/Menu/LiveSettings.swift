import SwiftUI

struct LiveSettings: View {
    @ObservedObject var live: LiveSession
    @ObservedObject var access: LiveAccess
    @ObservedObject private var pairing = Session.shared
    @State private var confirmForget = false
    @State private var showingMemory = false
    @State private var shortcuts = false

    @State private var draft = ""

    private var credentials: some View {
        VStack(alignment: .leading, spacing: 10) {
            switch access.presence {
            case .saved:
                HStack {
                    Label("Saved in Keychain", systemImage: "lock.fill").foregroundStyle(.mint)
                    Spacer()
                    Button("Forget saved key", role: .destructive) { confirmForget = true }
                        .confirmationDialog("Remove Scubadive’s API key from this Mac?", isPresented: $confirmForget) {
                            Button("Forget key", role: .destructive) { access.forget() }
                        }
                }
            case .missing:
                HStack(spacing: 10) {
                    SecureField("OpenAI API key", text: $draft)
                        .labelsHidden().textFieldStyle(.roundedBorder).controlSize(.large).privacySensitive()
                    Button("Save in Keychain") {
                        access.save(draft)
                        draft = ""
                    }.disabled(draft.isEmpty)
                }
                Text("Live reuses your saved key when you start a call.")
                    .font(.callout).foregroundStyle(.secondary)
            case .unavailable:
                HStack {
                    Label("Unlock Keychain to check your saved key.", systemImage: "lock")
                    Spacer()
                    Button("Check again") { access.refresh() }
                }
            }
            if !access.keyStatus.isEmpty { Text(access.keyStatus).font(.callout) }
            if let grant = pairing.liveAuthorization {
                PhonePermission(grant: grant, disabled: !access.ready) {
                    if let token = access.takeKey() { grant.arm(token) }
                }
            } else {
                Text("For iPhone Live, connect your phone from Phone using WebRTC.").font(.callout)
            }
        }
    }

    var body: some View {
        VStack(spacing: 0) {
            Picker("Settings", selection: $shortcuts) {
                Text("Live").tag(false)
                Text("Shortcuts").tag(true)
            }
            .labelsHidden().pickerStyle(.segmented).frame(width: 248).padding(.top, 14)
            if shortcuts {
                Form { LiveShortcutSettings() }.formStyle(.grouped).scrollContentBackground(.hidden)
            } else {
                livePreferences
            }
        }
        .oceanGlass(26)
        .onDisappear { draft = "" }
        .onChange(of: shortcuts) { _, _ in draft = "" }
        .onChange(of: access.keyStatus) { _, message in
            if !message.isEmpty { shortcuts = false }
        }
    }

    @ViewBuilder private var livePreferences: some View {
        Form {
            Section("OpenAI API key") { credentials }.disabled(live.phase != .idle)
            Section("Live on this Mac") {
                Toggle("Share primary screen and allow actions", isOn: $live.allowDesktop)
                if live.allowDesktop {
                    Text("OpenAI receives live video and snapshots. Hide sensitive content. Review each input request before it runs.")
                        .font(.callout).foregroundStyle(.orange)
                }
                Toggle("Browse in a separate Scubadive window", isOn: $live.allowBrowsing)
                if live.allowBrowsing {
                    Text("Approve each website. Visible page text can be sent to OpenAI. Use public pages only.")
                        .font(.callout).foregroundStyle(.secondary)
                }
                Toggle("Use remembered locations", isOn: $live.allowMemory)
                DisclosureGroup("Saved hints (\(live.memory.notes.count))", isExpanded: $showingMemory) {
                    if live.memory.notes.isEmpty { Text("No hints saved yet.") }
                    ForEach(live.memory.notes, id: \.self) { note in
                        HStack {
                            Text(verbatim: note)
                            Spacer()
                            Button("Forget") { live.forget(note) }
                        }
                    }
                }
                Text("These sharing options reset when Live ends. Only matching hints go to OpenAI.")
                    .font(.caption).foregroundStyle(.secondary)
            }.disabled(live.phase != .idle)
            Section("System Settings") {
                LabeledContent("Microphone and speakers") {
                    Button("Sound…") {
                        NSWorkspace.shared.open(URL(string: "x-apple.systempreferences:com.apple.Sound-Settings.extension")!)
                    }
                }
                LabeledContent("Access and permissions") {
                    Button("Check permissions") { ScubadiveHome.shared.show(.guide) }
                }
            }
        }
        .formStyle(.grouped).scrollContentBackground(.hidden)
        Divider()
        HStack(spacing: 16) {
            VStack(alignment: .leading, spacing: 3) {
                Text(live.allowDesktop ? "Microphone and screen · $0.07/min" : "Microphone only · $0.05/min")
                    .font(.headline)
                Text("OpenAI bills your project. Delegated tasks cost extra.").font(.caption).foregroundStyle(.secondary)
            }
            Spacer()
            Button("Start Live") { ScubadiveHome.shared.startLive() }
                .buttonStyle(.borderedProminent).controlSize(.large).buttonBorderShape(.capsule)
                .disabled(!access.ready || live.phase != .idle)
        }.padding(.horizontal, 22).padding(.vertical, 16)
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
            Text("Your project pays for voice ($0.05/min), optional camera ($0.07/min) and delegated work. Your key stays on this Mac. Keep Scubadive open until the call starts.")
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
