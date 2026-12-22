import SwiftUI
import UniformTypeIdentifiers
#if canImport(ScubadiveAccount)
import ScubadiveAccount
#endif

struct LiveModePicker: View {
    @ObservedObject var live: LiveSession
    var body: some View {
        Picker("Live mode", selection: $live.mode) {
            Text("Voice").tag(LiveSession.Mode.voice)
            Text("Talk & read").tag(LiveSession.Mode.read)
            Text("Text").tag(LiveSession.Mode.text)
        }
        .pickerStyle(.segmented).fixedSize()
        .disabled(live.fromPhone || live.changingMic || live.review != nil ||
                  (live.phase != .idle && live.phase != .talking))
    }
}

struct LiveApprovalPicker: View {
    @ObservedObject var live: LiveSession
    var body: some View {
        Picker("Mac actions", selection: $live.approvalPreference) {
            ForEach(LiveBehavior.Approvals.allCases, id: \.self) { mode in
                Text(mode.label).tag(mode)
            }
        }
        .disabled(live.phase != .idle || live.fromPhone)
        .help("Saved for calls started on this Mac. Phone calls keep their own reviews.")
    }
}

// Every surface uses the same grant, scoped to the remembered WebRTC pairing.
// Revoking access must also end an active phone session from any surface.
@MainActor struct PhoneLiveAccess: View {
    @ObservedObject var pairing: Session
    var compact = false
    @AppStorage(PhoneLive.handsFreePreference) private var handsFreePair = ""
    @AppStorage(PhoneLive.automaticPreference) private var automatic = false

    private var allowLive: Binding<Bool> {
        Binding(get: { automatic }, set: { enabled in
            automatic = enabled
            if !enabled {
                handsFreePair = ""
                pairing.liveAuthorization?.disconnect()
            }
        })
    }

    private func allowHandsFree(_ id: String) -> Binding<Bool> {
        Binding(get: { automatic && handsFreePair == id }, set: { enabled in
            guard automatic, pairing.rememberedPairID == id else { return }
            handsFreePair = enabled ? id : ""
            if !enabled { pairing.liveAuthorization?.disconnect() }
        })
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 8) {
            Toggle("Allow Live from a trusted phone", isOn: allowLive)
            if let id = pairing.rememberedPairID {
                Toggle("Allow Hands-free from this phone", isOn: allowHandsFree(id))
                    .disabled(!automatic)
                if automatic {
                    Text(handsFreePair == id
                        ? "On iPhone, choose Mac actions → Hands-free before calling. Turning this off ends phone control."
                        : "Enable here, then choose Hands-free on iPhone to click and type without review. Mistakes can change data.")
                        .font(.callout).foregroundStyle(.secondary)
                }
            } else if automatic {
                Button("Pair and remember a phone with WebRTC") { ScubadiveHome.shared.show(.phone) }
                    .buttonStyle(.link)
            }
            if !compact || !automatic {
                Text("A paired phone can start paid calls while this Mac is unlocked. Your phone and OpenAI see your primary screen. Your key stays on this Mac.")
                    .font(.callout).foregroundStyle(.secondary)
            }
        }
        .toggleStyle(.switch).controlSize(.small)
        .fixedSize(horizontal: false, vertical: true)
    }
}

struct LiveSettings: View {
    @ObservedObject var live: LiveSession
    @ObservedObject var access: LiveAccess
    @ObservedObject private var pairing = Session.shared
    @State private var confirmForget = false
    @State private var showingMemory = true
    @State private var memoryDraft = ""
    @AppStorage(LiveMemory.phoneKey) private var memoryPair = ""
    @AppStorage(LiveMemory.recallKey) private var recall = false
    @State private var confirmClearMemory = false
    @State private var confirmExcerpts = false
    private enum Tab { case live, assistant, privacy, shortcuts }
    @State private var tab = Tab.live
    @AppStorage(LiveBehavior.eagernessKey) private var eagerness = LiveBehavior.Eagerness.low
    @AppStorage(LiveBehavior.decisionsKey) private var quickDecisions = false
    @AppStorage(LiveBehavior.backendKey) private var backend = LiveBehavior.Backend.luna
    @AppStorage(LiveBehavior.speedKey) private var speed = LiveBehavior.Speed.standard
    @AppStorage("livePointerSpeed") private var mouse = "normal"
    @AppStorage(LiveBehavior.instructionsKey) private var instructions = ""
    @AppStorage(LiveCallTimer.key) private var timer = LiveCallTimer.unlimited
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @State private var previewing = false

    @AppStorage(AudioDevices.liveBuiltInKey) private var builtInMic = false
    @AppStorage("live.showCaptions") private var showCaptions = true
    @State private var draft = ""

    private var credentials: some View {
        VStack(alignment: .leading, spacing: 10) {
            switch access.presence {
            case .saved:
                HStack {
                    Label("Saved in Keychain", systemImage: "lock.fill").foregroundStyle(Color.diveLink)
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
        }
    }

    var body: some View {
        VStack(spacing: 0) {
            Picker("Settings", selection: $tab) {
                Text("Live").tag(Tab.live)
                Text("Assistant").tag(Tab.assistant)
                Text("Privacy").tag(Tab.privacy)
                Text("Shortcuts").tag(Tab.shortcuts)
            }
            .labelsHidden().pickerStyle(.segmented).frame(maxWidth: 414).padding(.top, 14)
            Group {
                if tab == .assistant {
                    assistantPreferences
                } else if tab == .privacy {
                    LivePrivacy(live: live)
                } else if tab == .shortcuts {
                    Form {
                        LiveShortcutSettings()
                    }.formStyle(.grouped).scrollContentBackground(.hidden)
                } else {
                    livePreferences
                }
            }
            .transition(.opacity)
            .animation(reduceMotion ? nil : .easeOut(duration: 0.15), value: tab)
        }
        .oceanGlass(26)
        .onDisappear { draft = "" }
        .onChange(of: tab) { _, _ in draft = "" }
        .onChange(of: access.keyStatus) { _, message in
            if !message.isEmpty { tab = .live }
        }
    }

    private var assistantPreferences: some View {
        Form {
            Section("Computer use") {
                LiveApprovalPicker(live: live)
                Text("Hands-free uses its own pointer and types without review. Move your mouse to pause. Set phone access separately in Live.")
                    .font(.callout).foregroundStyle(.secondary)
                HStack {
                    Text("Mouse speed")
                    Spacer()
                    Button("Preview") {
                        previewing = true
                        Task { await LiveDesktop.previewPointer(); previewing = false }
                    }.disabled(previewing || live.phase != .idle)
                    Picker("Mouse speed", selection: $mouse) {
                        Text("Deliberate").tag("slow")
                        Text("Default").tag("normal")
                        Text("Fastest").tag("fast")
                    }.labelsHidden().fixedSize()
                }
            }
            Section("Custom instructions") {
                TextField("Custom instructions", text: $instructions,
                          prompt: Text("Keep answers brief. Use short paragraphs for drafts."), axis: .vertical)
                    .labelsHidden()
                    .lineLimit(3...6).textFieldStyle(.plain).privacySensitive()
                    .onChange(of: instructions) { _, value in
                        if value.utf8.count > LiveBehavior.limit { instructions = LiveBehavior.bounded(value) }
                    }
                HStack {
                    Text("Saved in Mac preferences and sent to OpenAI on your next Mac call. Leave out secrets.")
                    Spacer()
                    Text("\(instructions.utf8.count)/\(LiveBehavior.limit) bytes").monospacedDigit()
                }.font(.caption).foregroundStyle(.secondary)
            }
            memoryControls
            Section("Conversation") {
                Picker("Speech eagerness", selection: $eagerness) {
                    Text("Patient").tag(LiveBehavior.Eagerness.low)
                    Text("Balanced").tag(LiveBehavior.Eagerness.medium)
                    Text("Quick").tag(LiveBehavior.Eagerness.high)
                }
                Text("Quick responds sooner. Choose Patient if you often pause or correct yourself. Applies to your next Mac or paired phone call.")
                    .font(.callout).foregroundStyle(.secondary)
            }
            Section {
                DisclosureGroup("Model and game options") {
                    Picker("Backend model", selection: $backend) {
                        ForEach(LiveBehavior.Backend.allCases, id: \.self) { value in
                            Text(value.label).tag(value)
                        }
                    }
                    .onChange(of: backend) { _, _ in live.cancelStandby() }
                    Text("Plans actions on your next Mac call, including calls from a paired iPhone. Voice stays on GPT-Live 1.2. Model access and pricing vary.")
                        .font(.callout).foregroundStyle(.secondary)
                    Picker("Model speed", selection: $speed) {
                        ForEach(LiveBehavior.Speed.allCases, id: \.self) { value in
                            Text(value == .priority ? "Priority (extra cost)" : value.rawValue).tag(value)
                        }
                    }
                    .onChange(of: speed) { _, _ in live.cancelStandby() }
                    Text(speed == .priority ? "Low reasoning effort with paid priority processing. Costs extra on Mac and paired phone calls. Requires model and project access."
                          : speed == .standard ? "Uses the model’s default reasoning effort."
                          : speed == .fast ? "Less reasoning for quicker responses. Complex tasks may need more guidance."
                          : "More reasoning for complex tasks. May take longer and cost more.")
                        .font(.callout).foregroundStyle(.secondary)
                    Toggle("Use OpenAI Decisions for game moves", isOn: $quickDecisions)
                        .disabled(live.phase != .idle || live.fromPhone)
                    Text("In Hands-free, interpret phrases like “Slide it to the left” on a focused 2048 board. This processes incoming speech throughout the call and may cost extra. Requires Decisions access. Plain arrows work without it.")
                        .font(.callout).foregroundStyle(.secondary)
                }
            }
        }.formStyle(.grouped).scrollContentBackground(.hidden)
    }

    private var memoryControls: some View {
        Section("Task memory") {
            Toggle("Use memory on this Mac", isOn: $live.allowMemory)
            if !live.memoryWarning.isEmpty {
                HStack {
                    Text(live.memoryWarning)
                    Button("Retry") { live.loadMemory() }
                }
            }
            if live.allowMemory {
                Button { tab = .privacy } label: {
                    Label("Learn from writing apps (\(live.contextApps.count) enabled)", systemImage: "hand.raised")
                }.buttonStyle(.link)
                Toggle("Recall recent requests from History", isOn: $recall)
                Toggle("Save preferences I teach Live", isOn: $live.learnPreferences)
                if live.learnPreferences {
                    Text("With History on, Live saves recognized preferences and browser tab corrections after calls. Saved notes stay until you forget them.")
                        .font(.caption).foregroundStyle(.secondary)
                    if recall {
                        Button("Learn from recent Mac calls") { live.learnRecentPreferences(); showingMemory = true }
                            .buttonStyle(.link)
                    }
                }
                if recall {
                    Text("Searches up to 30 days of requests. Delete a call to remove it from search.")
                        .font(.caption).foregroundStyle(.secondary)
                }
                if let id = pairing.rememberedPairID {
                    Toggle("Share memory with this paired phone", isOn: Binding(
                        get: { memoryPair == id },
                        set: { memoryPair = $0 ? id : "" }))
                }
            }
            Text("Live can send up to four matching notes, excerpts or requests to OpenAI per call. Model suggestions need approval.")
                .font(.callout).foregroundStyle(.secondary)
            if !live.observations.isEmpty {
                DisclosureGroup("Recent excerpts (\(live.observations.count))") {
                    Text("Up to 100 excerpts for 30 days. Choose which apps to include in Privacy.")
                        .font(.caption).foregroundStyle(.secondary)
                    ForEach(live.observations) { item in
                        HStack {
                            VStack(alignment: .leading) {
                                Text(LiveContext.apps[item.app] ?? item.app).font(.caption).foregroundStyle(.secondary)
                                Text(verbatim: item.text).privacySensitive()
                            }
                            Spacer()
                            Button("Forget") { live.forgetContext(item.id) }
                        }
                    }
                    Button("Clear excerpts", role: .destructive) { confirmExcerpts = true }
                        .confirmationDialog("Delete all excerpts?", isPresented: $confirmExcerpts) {
                            Button("Clear excerpts", role: .destructive) { live.forgetContext(nil) }
                        }
                }
            }
            DisclosureGroup("Saved notes (\(live.memory.notes.count) of \(LiveMemory.capacity))", isExpanded: $showingMemory) {
                ForEach(live.memory.notes, id: \.self) { note in
                    HStack {
                        Text(verbatim: note).privacySensitive()
                        Spacer()
                        Button("Forget") { live.forget(note) }
                    }
                }
                if live.memory.notes.count < LiveMemory.capacity {
                    let text = memoryDraft.trimmingCharacters(in: .whitespacesAndNewlines)
                    HStack {
                        TextField("New note", text: $memoryDraft, prompt: Text("I keep meeting notes in Obsidian"))
                            .labelsHidden()
                            .textFieldStyle(.roundedBorder).privacySensitive()
                        Button("Add") {
                            live.addTaskMemory(text)
                            memoryDraft = ""
                        }.disabled(!LiveMemory.valid(text) || live.memory.contains(text))
                    }
                    if !text.isEmpty && !LiveMemory.valid(text) {
                        Text("Use one line of up to 160 UTF-8 bytes. Leave out secrets.").font(.caption)
                    } else if live.memory.contains(text) {
                        Text("Already saved.").font(.caption)
                    }
                } else {
                    Text("Forget a note to make room for a new one.").font(.caption)
                }
                Text("Notes stay encrypted on this Mac until you forget them. Keep sensitive details out.")
                    .font(.caption).foregroundStyle(.secondary)
                if !live.memory.notes.isEmpty {
                    Button("Clear task memory", role: .destructive) { confirmClearMemory = true }
                        .confirmationDialog("Delete every saved note on this Mac?", isPresented: $confirmClearMemory) {
                            Button("Clear task memory", role: .destructive) { live.clearTaskMemory() }
                        } message: { Text("Call history stays separate.") }
                }
            }
        }
        .disabled(live.phase != .idle)
        .onDisappear { memoryDraft = "" }
    }

    @ViewBuilder private var livePreferences: some View {
        Form {
            #if canImport(ScubadiveAccount)
            if !pairing.dryRun, Bundle.main.object(forInfoDictionaryKey: "CLERK_PUBLISHABLE_KEY") != nil {
                Section("Scubadive account") {
                    AccountControls()
                    Text("Optional. You can pair a phone and use your own OpenAI key without signing in.")
                        .font(.caption).foregroundStyle(.secondary)
                }.disabled(live.phase != .idle)
            }
            #endif
            Section("OpenAI API key") { credentials }.disabled(live.phase != .idle)
            GoogleSettings(pairID: pairing.rememberedPairID)
                .disabled(live.phase != .idle)
            Section("Live on your phone") {
                PhoneLiveAccess(pairing: pairing)
                if let grant = pairing.liveAuthorization {
                    PhonePermission(grant: grant, disabled: !access.ready || live.phase != .idle) {
                        if let token = access.takeKey() { grant.arm(token) }
                    }
                }
            }
            Section("Call duration") {
                Picker("End Live after", selection: $timer) {
                    ForEach(LiveCallTimer.allCases, id: \.self) { option in
                        Text(option.label).tag(option)
                    }
                }.disabled(live.phase != .idle)
                Text("Applies to calls on this Mac, including control from a paired iPhone. Muting keeps the call running and billable. Choose End Live to stop.")
                    .font(.caption).foregroundStyle(.secondary)
            }
            Section("Mac microphone") {
                Picker("Live input", selection: $builtInMic) {
                    Text("System default").tag(false)
                    Text("Built-in microphone").tag(true)
                }
                .disabled(live.phase != .idle)
                .onChange(of: builtInMic) { _, _ in live.cancelStandby() }
                Text(builtInMic && AudioDevices.builtInUID == nil
                     ? "No built-in microphone is available. Choose System default to use voice."
                     : "This only affects Mac calls. Other apps can use a separate microphone.")
                    .font(.caption).foregroundStyle(.secondary)
            }
            Section("Replies and captions") {
                LiveModePicker(live: live)
                if live.mode == .voice {
                    Toggle("Mute spoken replies in voice mode", isOn: $live.quietReplies)
                    Toggle("Show captions in voice mode", isOn: $showCaptions)
                }
                Text(live.writtenReplies
                     ? "Speak commands and see only Live’s replies. Use the speaker during a call to hear them too. History is unchanged."
                     : "Talk & read keeps your mic on and shows only written replies. Text turns the mic off.")
                    .font(.caption).foregroundStyle(.secondary)
            }
            Section("Live on this Mac") {
                Toggle("Share primary screen and allow actions", isOn: $live.sharePreference)
                if live.allowDesktop {
                    Text("OpenAI receives live video and snapshots. Hide sensitive content. Choose which actions need review in Assistant.")
                        .font(.callout).foregroundStyle(.secondary)
                }
                if live.allowDesktop {
                    Toggle("Instant Connect", isOn: $live.instantConnect)
                    Text("Opening Live, hovering over the notch or Start Live, or ending a screen call sends settings to OpenAI to prepare your next call. Your screen and mic stay off until you start.")
                        .font(.callout).foregroundStyle(.secondary)
                }
                Toggle("Browse in a separate Scubadive window", isOn: $live.allowBrowsing)
                if live.allowBrowsing {
                    Text("Approve each website. Visible page text can be sent to OpenAI. Use public pages only.")
                        .font(.callout).foregroundStyle(.secondary)
                }
                Text("Screen sharing is remembered. Browsing resets when Live ends.")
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
                Text(live.allowDesktop ? "With screen · $0.07/min" : "Without screen · $0.05/min")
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

@MainActor struct LivePrivacy: View {
    @ObservedObject var live: LiveSession
    @AppStorage(LiveContext.pauseKey) private var pausedUntil = 0.0
    @ObservedObject private var pairing = Session.shared
    @State private var invalidApp = false
    private let indefinite = Date.distantFuture.timeIntervalSince1970

    private func pickApp() {
        let picker = NSOpenPanel()
        picker.allowedContentTypes = [.applicationBundle]
        picker.directoryURL = URL(fileURLWithPath: "/Applications")
        picker.prompt = "Hide app"
        guard picker.runModal() == .OK else { return }
        guard let url = picker.url, let id = Bundle(url: url)?.bundleIdentifier,
              !id.isEmpty, id != Bundle.main.bundleIdentifier else { invalidApp = true; return }
        invalidApp = false
        live.hideApp(id, name: url.deletingPathExtension().lastPathComponent)
    }

    var body: some View {
        Form {
            Section("Hide apps from screen sharing") {
                Text("Hide these apps’ windows from Mac video, snapshots and paired phone views. Copies in notifications or other apps may still appear.")
                    .font(.callout).foregroundStyle(.secondary)
                ForEach(live.hiddenApps.keys.sorted(), id: \.self) { id in
                    HStack {
                        Text(verbatim: live.hiddenApps[id] ?? id)
                        Spacer()
                        Button("Remove") { live.hideApp(id, name: nil) }
                    }
                }
                HStack {
                    Button { pickApp() } label: { Label("Hide an app…", systemImage: "plus") }
                    if live.phase != .idle || pairing.phase != .idle {
                        Text("End Live and disconnect the phone to edit.").font(.caption).foregroundStyle(.secondary)
                    }
                }
                if invalidApp { Text("Choose an installed app other than Scubadive.").font(.callout) }
            }
            .disabled(live.phase != .idle || pairing.phase != .idle)
            Section("Background memory") {
                Toggle("Use memory on this Mac", isOn: $live.allowMemory)
                    .disabled(live.phase != .idle)
                if !live.memoryWarning.isEmpty {
                    LabeledContent(live.memoryWarning) {
                        Button("Retry") { live.loadMemory() }.disabled(live.phase != .idle)
                    }
                }
                TimelineView(.periodic(from: .now, by: 15)) { context in
                    pauseControl(at: context.date)
                }
                Text("Pausing stops new excerpts. Previously saved text can still be recalled. Turn off an app below to stop both.")
                    .font(.callout).foregroundStyle(.secondary)
            }
            Section("Learn from writing apps") {
                Text("Every 15 seconds while Live is idle, Accessibility can read one short visible line near your cursor in the active editor. Only selected apps qualify. Filters can miss private details.")
                    .font(.callout).foregroundStyle(.secondary)
                LazyVGrid(columns: [GridItem(.adaptive(minimum: 185), spacing: 22)], spacing: 10) {
                    ForEach(LiveContext.apps.sorted(by: { $0.value < $1.value }), id: \.key) { app in
                        Toggle(app.value, isOn: Binding(
                            get: { live.contextApps.contains(app.key) },
                            set: { live.useContext(app.key, enabled: $0) }))
                            .toggleStyle(.switch).controlSize(.small)
                    }
                }
                .disabled(live.phase != .idle || !live.allowMemory)
                if live.phase != .idle {
                    Text("End Live to change memory sources.").font(.callout).foregroundStyle(.secondary)
                }
            }
            Section("What leaves this Mac") {
                VStack(alignment: .leading, spacing: 5) {
                    Label("Memory", systemImage: "lock").font(.headline)
                    Text("Notes and excerpts are encrypted on this Mac. Live can send up to four matches to OpenAI per call. Review or delete excerpts in Assistant.")
                        .font(.callout).foregroundStyle(.secondary)
                }
                VStack(alignment: .leading, spacing: 5) {
                    Label("Screen sharing", systemImage: "display").font(.headline)
                    Text("Live shares the primary display with OpenAI. Hidden apps are also skipped for writing excerpts. Turn screen sharing off for audio only.")
                        .font(.callout).foregroundStyle(.secondary)
                }
            }
        }
        .formStyle(.grouped).scrollContentBackground(.hidden)
    }

    private func pauseControl(at now: Date) -> some View {
        let paused = pausedUntil > now.timeIntervalSince1970
        let enabled = live.allowMemory && !live.contextApps.isEmpty
        return HStack {
            if paused {
                if pausedUntil >= indefinite {
                    Label("New excerpts paused", systemImage: "pause.circle")
                } else {
                    Label("Paused until \(Date(timeIntervalSince1970: pausedUntil), style: .time)", systemImage: "pause.circle")
                }
                Spacer()
                Button("Resume") { pausedUntil = 0 }
            } else {
                Label(enabled ? "New excerpts enabled" : "New excerpts off", systemImage: "text.quote")
                Spacer()
                Menu("Pause") {
                    Button("For 15 minutes") { pausedUntil = Date.now.addingTimeInterval(900).timeIntervalSince1970 }
                    Button("For one hour") { pausedUntil = Date.now.addingTimeInterval(3600).timeIntervalSince1970 }
                    Button("Until I resume") { pausedUntil = indefinite }
                }.fixedSize().disabled(!enabled)
            }
        }
    }
}

private struct PhonePermission: View {
    @ObservedObject var grant: PhoneLive
    let disabled: Bool
    let authorize: () -> Void
    var body: some View {
        VStack(alignment: .leading, spacing: 8) {
            if grant.armed || grant.requesting {
                Button("Cancel phone authorization") { grant.cancel() }
            } else {
                DisclosureGroup("Phone camera calls") {
                    Text("Approve each camera call here. Your project pays for voice, video and delegated work. Wait 45 seconds between starts.")
                        .font(.callout).foregroundStyle(.secondary)
                    Button("Allow one camera call", action: authorize).disabled(disabled)
                }
            }
            if !grant.status.isEmpty { Text(grant.status).font(.callout) }
        }
    }
}
