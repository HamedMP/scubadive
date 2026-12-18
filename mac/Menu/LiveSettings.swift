import SwiftUI

@MainActor final class LiveAccess: ObservableObject {
    @Published var key = ""
    @Published var useSaved = LiveKeychain.exists
    @Published var keyStatus = ""
    var ready: Bool { useSaved || !key.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty }

    func takeKey() -> String? {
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
            keyStatus = "Enter your OpenAI API key to start Live."
            return nil
        }
        key = ""
        return token
    }

}

struct LiveSettings: View {
    @ObservedObject var live: LiveSession
    @ObservedObject var access: LiveAccess
    @ObservedObject private var pairing = Session.shared
    @State private var confirmForget = false
    @State private var showingMemory = false
    @State private var shortcuts = false

    private var credentials: some View {
        VStack(alignment: .leading, spacing: 10) {
            Toggle("Use key saved in Keychain", isOn: $access.useSaved)
                .onChange(of: access.useSaved) { _, _ in access.key = "" }
            if access.useSaved {
                Button("Forget saved key", role: .destructive) { confirmForget = true }
                    .confirmationDialog("Remove Scubadive’s API key from this Mac?", isPresented: $confirmForget) {
                        Button("Forget key", role: .destructive) {
                            do {
                                try LiveKeychain.forget()
                                pairing.liveAuthorization?.cancel()
                                access.useSaved = false
                                access.keyStatus = "Saved key removed."
                            } catch { access.keyStatus = "Couldn’t remove the saved key." }
                        }
                    }
            } else {
                SecureField("OpenAI API key", text: $access.key)
                    .textFieldStyle(.roundedBorder).controlSize(.large).privacySensitive()
                HStack {
                    Button("Save in Keychain") {
                        guard let token = access.takeKey() else { return }
                        do {
                            try LiveKeychain.save(token)
                            access.useSaved = true
                            access.keyStatus = "Saved on this Mac."
                        } catch { access.keyStatus = "Couldn’t save. Check Keychain access or forget the existing key first." }
                    }.disabled(access.key.isEmpty)
                    Text("Optional. Unsaved keys last one request.").font(.caption).foregroundStyle(.secondary)
                }
            }
            if !access.keyStatus.isEmpty { Text(access.keyStatus).font(.callout) }
            if let grant = pairing.liveAuthorization {
                PhonePermission(grant: grant, disabled: !access.useSaved && access.key.isEmpty) {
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
        .onChange(of: access.keyStatus) { _, message in
            if !message.isEmpty { shortcuts = false }
        }
    }

    private var livePreferences: some View {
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
        .safeAreaInset(edge: .bottom, spacing: 0) {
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
            }.padding(.horizontal, 22).padding(.vertical, 16).background(.bar)
        }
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
