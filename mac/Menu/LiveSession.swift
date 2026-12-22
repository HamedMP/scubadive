import AppKit
import AVFoundation
import Network

private final class LiveNetworkPolicy: NSObject, URLSessionTaskDelegate {
    func urlSession(_ session: URLSession, task: URLSessionTask,
                    willPerformHTTPRedirection response: HTTPURLResponse,
                    newRequest request: URLRequest,
                    completionHandler: @escaping (URLRequest?) -> Void) {
        completionHandler(nil)
    }
}

@MainActor final class LiveSession: ObservableObject {
    static let shared = LiveSession()
    enum Phase { case idle, connecting, talking, closing }
    typealias JSON = LiveProtocol.JSON
    struct Review: Identifiable {
        let id = UUID()
        let title: String
        let detail: String
        let approve: String
        let preview: LiveDesktop.Preview?
    }

    @Published private(set) var phase: Phase = .idle
    @Published private(set) var muted = false
    @Published private(set) var textMode = UserDefaults.standard.bool(forKey: "live.textMode")
    enum Mode { case voice, read, text }
    @Published private(set) var readMode = UserDefaults.standard.bool(forKey: "live.readMode")
    var writtenReplies: Bool { readMode && !textMode && !fromPhone }
    var mode: Mode {
        get { textMode ? .text : writtenReplies ? .read : .voice }
        set {
            guard !fromPhone, !changingMic, review == nil, phase == .idle || phase == .talking else { return }
            if newValue != .text {
                readMode = newValue == .read
                UserDefaults.standard.set(readMode, forKey: "live.readMode")
                quietReplies = readMode || UserDefaults.standard.bool(forKey: "live.quietReplies")
            }
            setTextMode(newValue == .text)
        }
    }
    private var voiceMuted = false
    private var fallbackReply = false
    // Delegate text is authoritative for work turns. Voice captions can
    // arrive before, during or after the actual operation.
    private var delegatedReply = false
    private var operationTurn = false
    private var transcriptReceived: ContinuousClock.Instant?
    private var firstToolPending: (id: String, transcript: ContinuousClock.Instant)?
    private var voiceCaption = ""

    @Published var quietReplies = UserDefaults.standard.bool(forKey: "live.quietReplies") {
        didSet {
            if !readMode { UserDefaults.standard.set(quietReplies, forKey: "live.quietReplies") }
            audio.quietReplies = textMode || quietReplies
            rtc?.quietReplies = textMode || quietReplies
            if !fromPhone { history.add(.session, quietReplies ? "Spoken replies muted" : "Spoken replies enabled") }
        }
    }
    @Published private(set) var changingMic = false
    @Published private(set) var status = ""
    @Published private(set) var heard = ""
    @Published private(set) var spoken = ""
    func captionSpace(on display: CGDirectDisplayID) -> CaptionSpace? {
        rtc?.captionSpace(display)
    }

    @Published private(set) var captionStyle = CaptionStyle()
    @Published private(set) var review: Review?
    @Published private(set) var memory = LiveMemory()
    private static let screenPreference = "live.sharePrimary"
    private static var defaultScreen: Bool { UserDefaults.standard.object(forKey: screenPreference) as? Bool ?? true }
    @Published var allowDesktop = LiveSession.defaultScreen
    @Published private(set) var preferredApprovals = LiveBehavior.Approvals.load()
    var approvalPreference: LiveBehavior.Approvals {
        get { preferredApprovals }
        set {
            guard phase == .idle, !fromPhone else { return }
            UserDefaults.standard.set(newValue.rawValue, forKey: LiveBehavior.Approvals.key)
            preferredApprovals = newValue
        }
    }
    var handsFree: Bool {
        !offscreen && (!fromPhone || wire.behavior.phoneHandsFree) && allowDesktop && (phase == .idle ? preferredApprovals : wire.behavior.approvals) == .handsFree
    }

    private var usesTargetChecks: Bool {
        (!fromPhone || wire.behavior.phoneHandsFree) && wire.desktop && wire.behavior.approvals.usesTargetChecks
    }

    var sharePreference: Bool {
        get { allowDesktop }
        set {
            guard phase == .idle else { return }
            UserDefaults.standard.set(newValue, forKey: Self.screenPreference)
            if !newValue { cancelStandby() }
            allowDesktop = newValue
        }
    }
    private var history: LiveHistory { .shared }
    private var appObserver: NSObjectProtocol?
    private var lastOutbound = ""
    private var phoneFrames = 0
    private var liveCanvas: (id: UUID, document: LiveCanvas)?
    @Published var allowMemory = UserDefaults.standard.bool(forKey: LiveMemory.enabledKey) {
        didSet { UserDefaults.standard.set(allowMemory, forKey: LiveMemory.enabledKey); refreshSampler(); cancelStandby() }
    }
    @Published var allowBrowsing = false
    private var directions = LiveDirections()
    private var requestedSite: URL?
    private var siteExpires = ContinuousClock.now
    private var terminalRequired = false
    private func noteRequest(_ request: String) {
        terminalRequired = LiveProtocol.requiresTerminal(request)
        requestedSite = wire.videoInput ? LiveBrowser.requestedSite(request) : nil
        siteExpires = .now + .seconds(15)
    }
    @Published private var autoplay: Task<Void, Never>?
    @Published private var arrowTask: Task<Void, Never>?
    private var pendingArrows = [String]()
    private var lastHeard = 0
    private var lastSpoken = 0
    private var since = ContinuousClock.now
    private var callTimer = LiveCallTimer.unlimited
    private var elapsed: Int { Int(since.duration(to: .now).components.seconds) }
    var callTime: String { phase == .talking ? callTimer.readout(elapsed: elapsed) : phase == .closing ? "Ending Live" : "Starting Live" }
    var endingSoon: Bool { phase == .talking && (callTimer.seconds.map { $0 - elapsed <= 60 } ?? false) }
    private var idleStatus: String {
        if fromPhone { return "Listening on iPhone" }
        if textMode { return working ? "Live" : "Type a message" }
        return muted ? "Muted · Session still active" : "Listening"
    }
    @Published private(set) var writing = false
    @Published private(set) var working = false {
        didSet {
            if phase == .talking { status = idleStatus }
            if working != oldValue { scheduleOffer() }
        }
    }
    enum TaskScreen { case here, offer, away }
    @Published private(set) var taskScreen = TaskScreen.here
    @Published private(set) var taskActivity = [String]()
    @Published private(set) var needsDesktop = false
    @Published private(set) var taskReply = ""
    var offscreen: Bool { taskScreen == .away }
    var canMoveTask: Bool {
        phase == .talking && wire.desktop && review == nil && !desktopCommand &&
            arrowTask == nil && autoplay == nil && !changingMic
    }
    var canBringBack: Bool { canMoveTask && command == nil }
    var taskCanvas: LiveCanvas? {
        guard liveCanvas?.document == LiveWorkspace.shared.canvas else { return nil }
        return liveCanvas?.document
    }

    private var workspaceID = UUID()
    private var offerTimer: Task<Void, Never>?
    private var offered = false
    private var lastToolNeedsDesktop = false

    private func scheduleOffer() {
        offerTimer?.cancel()
        offerTimer = nil
        guard working else {
            dismissOffer()
            lastToolNeedsDesktop = false
            return
        }
        if offscreen { taskReply = ""; needsDesktop = false }
        guard !offered, !offscreen, !fromPhone, wire.desktop, phase == .talking else { return }
        offerTimer = Task { [weak self] in
            do { try await Task.sleep(for: .seconds(12)) } catch { return }
            // Wait out a pending review or a short input batch. Never offer
            // to move a task that still depends on a foreground Mac app.
            for _ in 0..<18 {
                guard let self, self.working, !self.offscreen, !self.offered else { return }
                if self.canMoveTask && !self.lastToolNeedsDesktop { break }
                do { try await Task.sleep(for: .seconds(1)) } catch { return }
            }
            guard let self, self.working, self.canMoveTask, !self.lastToolNeedsDesktop else { return }
            self.offered = true
            self.taskScreen = .offer
            do { try await Task.sleep(for: .seconds(15)) } catch { return }
            self.dismissOffer()
        }
    }

    func dismissOffer() {
        if taskScreen == .offer { taskScreen = .here }
    }

    func moveTask() {
        guard canMoveTask, !offscreen, LiveWorkspace.shared.separateScreen() else { return }
        discardDrawingPreview()
        guard fromPhone || rtc?.setScreenShared(false) == true else {
            LiveWorkspace.shared.bringBack()
            stop("Couldn’t pause sharing. Live stopped.")
            return
        }
        offered = true
        offerTimer?.cancel()
        cancelVoiceInput()
        snapshotTimer?.cancel()
        directions = LiveDirections()
        desktop.endSession()
        LiveAnnotation.clear()
        if let appObserver { NSWorkspace.shared.notificationCenter.removeObserver(appObserver) }
        appObserver = nil
        workspaceID = UUID()
        phoneScreen.discard()
        taskScreen = .away
        spoken = ""
        needsDesktop = false
        taskReply = ""
        history.add(.session, "Separate workspace · Mac video and input paused")
    }

    func bringTaskHere() {
        guard offscreen, canBringBack else { return }
        guard fromPhone || rtc?.setScreenShared(true) == true else {
            stop("Couldn’t resume screen sharing. Live stopped.")
            return
        }
        desktop = LiveDesktop()
        workspaceID = UUID()
        taskScreen = .here
        needsDesktop = false
        observeDesktop()
        LiveWorkspace.shared.bringBack()
        history.add(.session, "Primary screen sharing resumed")
    }

    @Published private(set) var iPhone: LiveIPhone?
    private var deviceExpiry: Task<Void, Never>?
    private var wire = LiveProtocol(desktop: false, memory: false)
    private var desktop = LiveDesktop()
    private var snapshotID = 0
    private let audio = LiveAudio()
    var standardAudio: Bool { phase == .talking && !fromPhone && !allowDesktop && audio.usingFallback }
    private var rtc: LiveRTC?
    private var standby: LiveRTC?
    private var standbyMonitor: NWPathMonitor?
    private var standbyPath: NWPath?
    private var resumePrewarming: ContinuousClock.Instant?
    private var expiry: Task<Void, Never>?
    @Published var instantConnect = UserDefaults.standard.bool(forKey: LiveRTC.instantKey) {
        didSet {
            UserDefaults.standard.set(instantConnect, forKey: LiveRTC.instantKey)
            if !instantConnect {
                cancelStandby()
                resumePrewarming = nil
            }
        }
    }

    func cancelStandby() {
        standbyMonitor?.cancel()
        standbyMonitor = nil
        standbyPath = nil
        expiry?.cancel()
        expiry = nil
        standby?.close()
        standby = nil
    }

    private func canPrewarm(at now: ContinuousClock.Instant = .now) -> Bool {
        resumePrewarming.map { now >= $0 } ?? true
    }

    private func rejectInstantTicket(at now: ContinuousClock.Instant = .now) {
        resumePrewarming = now.advanced(by: .seconds(300))
    }

    func prepareScreenCall() {
        guard instantConnect, canPrewarm(), phase == .idle, allowDesktop, standby == nil,
              LiveShortcuts.shared.desktopActive, CGPreflightScreenCaptureAccess(),
              let key = try? LiveKeychain.read(interactive: false) else { return }
        let config = LiveProtocol(desktop: true, memory: storeReady && allowMemory, browsing: true, behavior: .local(),
                                  google: LiveGoogle.enabled, recall: !contextApps.isEmpty || (history.enabled && UserDefaults.standard.bool(forKey: LiveMemory.recallKey)), streamInputs: true)
        guard let session = config.start()["session"] as? JSON else { return }
        let peer = LiveRTC()
        standby = peer
        peer.prepare(key: key, session: session)
        // The SDP offer includes local ICE candidates. Never keep it across
        // a network change, or let a late callback close an activated peer.
        let monitor = NWPathMonitor()
        standbyMonitor = monitor
        monitor.pathUpdateHandler = { [weak self, weak peer] path in
            Task { @MainActor in
                guard let self, let peer, self.standby === peer else { return }
                if path.status != .satisfied || self.standbyPath.map({ $0 != path }) == true {
                    self.cancelStandby()
                } else {
                    self.standbyPath = path
                }
            }
        }
        monitor.start(queue: .main)
        expiry = Task { [weak self, weak peer] in
            guard let peer else { return }
            let lifetime = await peer.standbyLifetime()
            guard !Task.isCancelled, self?.standby === peer else { return }
            do { try await Task.sleep(for: .seconds(lifetime)) } catch { return }
            if self?.standby === peer { self?.cancelStandby() }
        }
    }
    private var network: URLSession?
    private var socket: URLSessionWebSocketTask?
    private var run = UUID()
    private var opening: Task<Void, Never>?
    private var reader: Task<Void, Never>?
    private var writer: Task<Void, Never>?
    private var deadline: Task<Void, Never>?
    private weak var controllingPhone: PhoneLive?
    var fromPhone: Bool { controllingPhone != nil }
    private var phoneDeadline: Task<Void, Never>?
    private var phoneScreen = LiveDesktop()
    private var sentPreview: UUID?
    private var phoneEventIDs = Set<String>()
    @Published private var command: Task<Void, Never>? {
        didSet { if command == nil { desktopCommand = false } }
    }
    @Published private var desktopCommand = false
    private var shortcutTask: Task<Void, Never>?
    private var expiredDelegations = Set<String>()
    private var arrowDelegation: String?
    private var interruptedArrows = Set<String>()
    private var redirectWords = ""
    private var redirectEnd = 0

    // A game loop can otherwise hold a review through several new speech
    // turns. A change of task can cancel arrows, never approve any input.
    private func interruptArrows(_ event: JSON) {
        guard let id = arrowDelegation, let delta = event["delta"] as? String else { return }
        if let start = event["start_ms"] as? Int, start - redirectEnd > 1500 { redirectWords = "" }
        redirectEnd = event["end_ms"] as? Int ?? redirectEnd
        redirectWords = String((redirectWords + delta).suffix(240))
        guard Self.changesTask(redirectWords) else { return }
        interruptedArrows.insert(id)
        arrowDelegation = nil
        redirectWords = ""
        history.diagnostic("Interrupted arrow sequence on a new request")
        if let review, review.preview != nil { decide(review.id, allow: false, source: "new request") }
    }

    static func changesTask(_ text: String) -> Bool {
        let words = text.lowercased().split { !$0.isLetter }.joined(separator: " ")
        guard !["after that", "when you finish", "when done"].contains(where: words.contains) else { return false }
        let padded = " " + words + " "
        return ["stop", "wait", "cancel", "pause", "instead", "open", "settings", "switch to",
                "go to", "start over", "new game", "go back", "check my", "look up"].contains {
            padded.contains(" " + $0 + " ")
        }
    }
    private var canvasStream: LiveCanvas.Stream?

    private func discardDrawingPreview() {
        guard canvasStream != nil else { return }
        canvasStream = nil
        LiveWorkspace.shared.cancelPreview()
    }

    private func previewDrawing(_ body: JSON, delegation: String) {
        guard !offscreen, command == nil, !delegation.isEmpty, responseStart?.delegation == delegation else { return }
        switch body["type"] as? String {
        case "response.output_item.added":
            discardDrawingPreview()
            guard let item = body["item"] as? JSON, item["type"] as? String == "function_call",
                  item["name"] as? String == "update_canvas", let call = item["call_id"] as? String,
                  wire.canPreview(call, delegation: delegation),
                  item["pending_safety_checks"] == nil || (item["pending_safety_checks"] as? [JSON])?.isEmpty == true,
                  let id = item["id"] as? String, (1...256).contains(id.utf8.count) else { return }
            canvasStream = LiveCanvas.Stream(itemID: id, callID: call)
        case "response.function_call_arguments.delta":
            guard let id = body["item_id"] as? String, canvasStream?.itemID == id,
                  let delta = body["delta"] as? String, let partial = canvasStream?.receive(delta) else { return }
            let workspace = LiveWorkspace.shared
            let previous = liveCanvas?.document
            if let page = try? partial.composed(over: previous == workspace.canvas ? previous : nil) {
                workspace.preview(page)
            }
        default: break
        }
    }

    private var toolNumber = 0
    private var firstDeltaSeen = false
    private var delegationStart: (id: String, time: ContinuousClock.Instant)?
    private var responseTimer: Task<Void, Never>?
    private var pendingContinuation: (delegation: String, sent: ContinuousClock.Instant)?
    private var responseProgress = ContinuousClock.now
    private var responseStart: (delegation: String, time: ContinuousClock.Instant)? {
        didSet {
            if oldValue?.delegation != responseStart?.delegation { discardDrawingPreview() }
            watchResponse()
        }
    }

    private func milliseconds(since start: ContinuousClock.Instant) -> Int64 {
        let elapsed = start.duration(to: .now).components
        return elapsed.seconds * 1000 + elapsed.attoseconds / 1_000_000_000_000_000
    }
    private var snapshotTimer: Task<Void, Never>?
    private var decision: CheckedContinuation<Bool, Never>?
    private var muteID: String?
    private var muteTimer: Task<Void, Never>?
    private var outbound: [(String, Bool)] = []
    private var finishMessage = ""
    private init() {}

    @Published private(set) var memoryWarning = ""
    @Published private(set) var observations: [LiveMemoryStore.Observation] = []
    @Published private(set) var contextApps = Set(UserDefaults.standard.stringArray(forKey: "live.context.apps") ?? [])
    private var sampler: Task<Void, Never>?
    private var storeReady = false
    @Published private(set) var hiddenApps = ScreenPrivacy.current.apps

    func hideApp(_ id: String, name: String?) {
        guard phase == .idle, Session.shared.phase == .idle, id != Bundle.main.bundleIdentifier else { return }
        hiddenApps[id] = name
        UserDefaults.standard.set(hiddenApps, forKey: ScreenPrivacy.key)
        cancelStandby()
    }

    @Published var learnPreferences = UserDefaults.standard.bool(forKey: LiveMemory.learnKey) {
        didSet { UserDefaults.standard.set(learnPreferences, forKey: LiveMemory.learnKey) }
    }

    private func learn(_ record: LiveHistory.Record) {
        guard storeReady, allowMemory, learnPreferences, history.enabled else { return }
        var updated = memory
        for note in LiveHistory.lessons(record) where LiveMemory.valid(note) {
            if let divider = note.range(of: " tabs · ") {
                let app = String(note[..<divider.lowerBound])
                for old in LiveHistory.TabShortcut.allCases { updated.remove(old.note(for: app)) }
            }
            if updated.notes.count < LiveMemory.capacity && !updated.contains(note) { updated.add(note) }
        }
        if updated.notes != memory.notes { persist(updated) }
    }

    func learnRecentPreferences() {
        guard phase == .idle, UserDefaults.standard.bool(forKey: LiveMemory.recallKey) else { return }
        let cutoff = Date().addingTimeInterval(-30 * 86400)
        for record in history.sessions.prefix(20).reversed() where record.mode == "Mac + screen" &&
            record.started >= cutoff && record.ended != nil { learn(record) }
    }

    private func tabKeys(next: Bool, app: String) -> [String] {
        if memoryAvailable, let match = LiveHistory.TabShortcut.allCases.first(where: { memory.contains($0.note(for: app)) }) {
            history.add(.result, "Using saved tab shortcut")
            return match.keys(next: next)
        }
        return LiveHistory.TabShortcut.brackets.keys(next: next)
    }

    func loadMemory() {
        let store = LiveMemoryStore.shared
        do {
            var notes = try store.notes()
            let defaults = UserDefaults.standard
            if let legacy = defaults.stringArray(forKey: LiveMemory.key) {
                if notes.isEmpty && !legacy.isEmpty {
                    try store.saveNotes(legacy)
                    notes = try store.notes()
                }
                // Only retire a legacy copy after a verified, exact migration.
                guard notes == legacy else { throw LiveProtocol.Failure.invalid }
                defaults.removeObject(forKey: LiveMemory.key)
            }
            memory = LiveMemory(notes)
            storeReady = true
            observations = try store.observations()
            memoryWarning = ""
            if defaults.bool(forKey: "live.taskMemory.learnRecentOnce") {
                learnRecentPreferences()
                if storeReady { defaults.removeObject(forKey: "live.taskMemory.learnRecentOnce") }
            }
            refreshSampler()
        } catch { storeFailure() }
    }

    private func storeFailure() {
        storeReady = false
        sampler?.cancel()
        memoryWarning = "Memory unavailable. Unlock Keychain and try again."
    }

    @discardableResult private func persist(_ edited: LiveMemory) -> Bool {
        guard storeReady else { return false }
        do {
            try LiveMemoryStore.shared.saveNotes(edited.notes)
            memory = edited
            return true
        } catch { storeFailure(); return false }
    }

    func forget(_ value: String) {
        guard phase == .idle else { return }
        var updated = memory
        updated.remove(value)
        persist(updated)
    }

    func clearTaskMemory() {
        guard phase == .idle else { return }
        persist(LiveMemory())
    }

    func addTaskMemory(_ text: String) {
        guard phase == .idle, LiveMemory.valid(text), !memory.contains(text),
              memory.notes.count < LiveMemory.capacity else { return }
        var updated = memory
        updated.add(text)
        persist(updated)
    }

    func forgetContext(_ id: Int64?) {
        guard phase == .idle, storeReady else { return }
        do {
            let store = LiveMemoryStore.shared
            if let id { try store.forget(id) } else { try store.clearObservations() }
            observations = try store.observations()
        } catch { storeFailure() }
    }

    func useContext(_ app: String, enabled: Bool) {
        guard LiveContext.apps[app] != nil else { return }
        if enabled { contextApps.insert(app) } else { contextApps.remove(app) }
        UserDefaults.standard.set(Array(contextApps), forKey: "live.context.apps")
        refreshSampler()
    }

    private func refreshSampler() {
        sampler?.cancel()
        guard storeReady, allowMemory, !contextApps.isEmpty else { return }
        sampler = Task { [weak self] in
            while !Task.isCancelled {
                do { try await Task.sleep(for: .seconds(15)) } catch { return }
                self?.sampleContext()
            }
        }
    }

    private func sampleContext() {
        guard storeReady, allowMemory, !fromPhone, phase == .idle,
              LiveShortcuts.shared.desktopActive,
              CGEventSource.secondsSinceLastEventType(.combinedSessionState, eventType: .keyDown) >= 5,
              let value = LiveContext.read(allowed: contextApps.filter { !ScreenPrivacy.current.blocked($0) }),
              contextApps.contains(value.app), LiveMemory.valid(value.text),
              !(observations.first?.text == value.text && observations.first?.app == value.app)
        else { return }
        do {
            observations = try LiveMemoryStore.shared.observe(app: value.app, text: value.text)
        } catch { storeFailure() }
    }

    private func contextHints() -> [String] {
        let cutoff = Date().addingTimeInterval(-30 * 86400)
        return observations.compactMap { item in
            guard item.date >= cutoff, contextApps.contains(item.app), !ScreenPrivacy.current.blocked(item.app),
                  let name = LiveContext.apps[item.app] else { return nil }
            let prefix = name + " · "
            var hint = prefix
            for character in item.text {
                guard hint.utf8.count + character.utf8.count <= 160 else { break }
                hint.append(character)
            }
            return hint
        }
    }

    private func arm(_ seconds: Int, _ action: @escaping @MainActor () -> Void) {
        deadline?.cancel()
        deadline = Task {
            do { try await Task.sleep(for: .seconds(seconds)) } catch { return }
            action()
        }
    }

    @Published private(set) var compactHandoff = false
    func expandHandoff() { compactHandoff = false }
    private var pendingHandoff: String?
    private var phonePairID: String?
    private var activePair: String? {
        guard let id = phonePairID, let key = controllingPhone?.trustedKey(), PhoneLive.pairID(key) == id else { return nil }
        return id
    }
    private var memoryAvailable: Bool {
        guard storeReady, allowMemory, wire.memory else { return false }
        if !fromPhone { return true }
        guard let pair = activePair else { return false }
        return wire.phoneMemory && UserDefaults.standard.string(forKey: LiveMemory.phoneKey) == pair
    }

    func handoff(_ message: String) -> Bool {
        guard iPhone == nil, !fromPhone, LiveProtocol.typed(message) != nil else { return false }
        if phase != .idle { return submitText(message) }
        ScubadiveHome.shared.startLive(handoff: message)
        return phase == .connecting
    }

    func start(key: String, handoff: String? = nil, iPhone device: LiveIPhone? = nil) {
        guard phase == .idle else { return }
        let token = key.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !token.isEmpty, token.utf8.allSatisfy({ (33...126).contains($0) }) else {
            status = "Enter your OpenAI API key."
            return
        }
        let id = UUID()
        run = id
        if device != nil {
            cancelStandby()
            allowDesktop = false
        }
        iPhone = device
        history.start(screen: allowDesktop, iPhoneTarget: device != nil)
        compactHandoff = handoff != nil
        pendingHandoff = handoff
        textMode = handoff != nil || UserDefaults.standard.bool(forKey: "live.textMode")
        voiceMuted = false
        if readMode { quietReplies = true }
        muted = textMode
        audio.quietReplies = textMode || quietReplies
        lastOutbound = ""
        wire = LiveProtocol(desktop: allowDesktop, memory: storeReady && allowMemory, browsing: allowDesktop || allowBrowsing, behavior: .local(),
                                  google: LiveGoogle.enabled, recall: !contextApps.isEmpty || (history.enabled && UserDefaults.standard.bool(forKey: LiveMemory.recallKey)), streamInputs: true, controlsIPhone: device != nil)
        history.diagnostic(wire.behavior.modelDiagnostic)
        history.add(.approval, device.map { $0.handsFree ? "iPhone · Hands-free" : "iPhone · Review each action" } ?? "Mac action reviews · " + wire.behavior.approvals.label)
        if handsFree && wire.behavior.quickDecisions { history.diagnostic("Decisions · game move trigger requested") }
        memory = LiveMemory(memory.notes)
        desktop = LiveDesktop()
        snapshotID = 0
        phase = .connecting
        status = "Checking access…"
        LiveHUD.shared.show()
        finishMessage = ""
        opening = Task {
            if let device {
                status = "Connecting to iPhone…"
                arm(40) { self.finish("iPhone connection timed out.") }
                do { try await device.connect() }
                catch {
                    if run == id { finish((error as? LiveIPhone.Failure)?.message ?? "Couldn’t start iPhone control.") }
                    return
                }
                guard run == id, phase == .connecting else { return }
                deadline?.cancel()
                deviceExpiry = Task { [weak self = self] in
                    do { try await Task.sleep(for: .seconds(900)) } catch { return }
                    if self?.run == id { self?.stop("iPhone session ended.") }
                }
            }
            if !textMode, !(await AVCaptureDevice.requestAccess(for: .audio)) {
                if run == id { finish("Allow Scubadive in Privacy & Security → Microphone.") }
                return
            }
            guard run == id, phase == .connecting else { return }
            if wire.desktop {
                guard CGPreflightScreenCaptureAccess() || CGRequestScreenCaptureAccess() else {
                    finish("Allow Screen Recording for Scubadive and reopen the app.")
                    return
                }
                guard AXIsProcessTrustedWithOptions(["AXTrustedCheckOptionPrompt": true] as CFDictionary) else {
                    finish(ControlPermission.guidance)
                    return
                }
            }
            guard run == id, phase == .connecting else { return }
            if wire.desktop {
                // Instant Connect only saves time if we prepared before Start.
                let prepared = standby
                standby = nil
                cancelStandby()
                let peer = prepared ?? LiveRTC()
                history.diagnostic("Access granted · requesting video session")
                guard let session = wire.start()["session"] as? JSON else { finish("Configuration failed."); return }
                await openVideo(peer, key: token, session: session, id: id, instant: prepared != nil)
                // A rejection callback may already have scheduled a replacement.
                guard rtc === peer else { return }
            } else {
                do {
                    if !textMode { try await openAudio(id) }
                } catch {
                    guard run == id else { return }
                    finish("Couldn’t open Mac audio. Choose a working mic and speakers in Sound settings and try again.")
                    return
                }
                guard run == id, phase == .connecting else { return }
                if !textMode { history.diagnostic(audio.usingFallback ? "Standard audio fallback active" : "Audio graph ready") }
                connect(token, id: id)
            }
            guard run == id else { return }
            opening = nil
        }
    }

    private func openVideo(_ peer: LiveRTC, key: String, session: JSON, id: UUID, instant: Bool) async {
        guard run == id, phase == .connecting, !Task.isCancelled else { return }
        rtc = peer
        peer.quietReplies = textMode || quietReplies
        peer.setMuted(textMode)
        peer.diagnostic = { [weak self] message in
            if self?.run == id { self?.history.diagnostic(message) }
        }
        status = "Connecting with screen sharing…"
        arm(35) { self.finish("Screen connection timed out.") }
        do {
            try await peer.connect(key: key, session: session, onTicketRejected: { [weak self, weak peer] in
                guard let self, let peer, self.run == id, self.phase == .connecting,
                      self.rtc === peer, instant else { return }
                self.rtc = nil
                self.rejectInstantTicket()
                self.history.diagnostic("Retrying once with standard WebRTC · Instant Connect paused for 5 minutes")
                self.opening = Task { [weak self] in
                    guard let self, self.run == id, self.phase == .connecting, !Task.isCancelled else { return }
                    guard LiveShortcuts.shared.desktopActive, AXIsProcessTrusted(), CGPreflightScreenCaptureAccess()
                    else { self.finish("Check Mac screen and control access before starting Live."); return }
                    await self.openVideo(LiveRTC(), key: key, session: session, id: id, instant: false)
                    if self.run == id { self.opening = nil }
                }
            }, onEvent: { [weak self, weak peer] event in
                if let self, let peer, self.run == id, self.rtc === peer { self.handle(event) }
            }, onFailure: { [weak self, weak peer] message in
                if let self, let peer, self.run == id, self.rtc === peer { self.finish(message) }
            })
        } catch {
            if run == id, rtc === peer {
                history.diagnostic("Screen setup error code " + String((error as NSError).code))
                finish((error as? LocalizedError)?.errorDescription ?? "Couldn’t start a screen call. Check network and project access.")
            }
        }
    }

    private func openAudio(_ id: UUID) async throws {
        audio.muted = true
        try await audio.start(onPacket: { [weak self = self] pcm in
            guard let self, self.run == id, self.phase == .talking, !self.textMode, !self.audio.muted else { return }
            self.send(LiveProtocol.event("session.input_audio.append", ["audio": pcm.base64EncodedString()]))
        }, onError: { [weak self = self] in
            if self?.run == id { self?.stop("Audio route interrupted. Check your input and output.") }
        })
    }

    private func connect(_ token: String, id: UUID, attached: URL? = nil) {
        let config = URLSessionConfiguration.ephemeral
        config.urlCache = nil
        config.httpCookieStorage = nil
        config.urlCredentialStorage = nil
        let client = URLSession(configuration: config, delegate: LiveNetworkPolicy(), delegateQueue: nil)
        network = client
        var request = URLRequest(url: attached ?? URL(string: "wss://api.openai.com/v1/live/sessions")!)
        request.setValue("Bearer " + token, forHTTPHeaderField: "Authorization")
        let ws = client.webSocketTask(with: request)
        ws.maximumMessageSize = 8 * 1024 * 1024
        socket = ws
        status = "Connecting to GPT-Live…"
        arm(20) { self.finish("Connection timed out. Check network and API access.") }
        ws.resume()
        reader = Task {
            do {
                while run == id {
                    let packet = try await ws.receive()
                    guard run == id else { return }
                    guard case let .string(text) = packet,
                          let event = try JSONSerialization.jsonObject(with: Data(text.utf8)) as? JSON else {
                        finish("Unexpected Live message.")
                        return
                    }
                    if attached != nil {
                        // Audio plays on the phone. Ignore its high-frequency packets
                        // before accounting for replay IDs on long calls.
                        if event["type"] as? String == "session.output_audio.delta" { continue }
                        // Sideband replays recent events on attachment. Never execute an item twice.
                        if let eventID = event["event_id"] as? String {
                            guard phoneEventIDs.insert(eventID).inserted else { continue }
                            if phoneEventIDs.count > 100_000 { stop("Event limit reached."); return }
                        }
                        // Creation already succeeded. An attached connection may miss
                        // session.started when the replay window has expired.
                        if phase == .connecting { beginTalking() }
                    }
                    handle(event)
                }
            } catch {
                if run == id { transportFailed() }
            }
        }
        if attached == nil { send(wire.start()) }
    }

    // One writer preserves event ordering. Never replay a backlog of speech
    // or retry a tool on a new connection.
    private func send(_ event: JSON) {
        if let type = event["type"] as? String, type != "session.input_audio.append" {
            lastOutbound = type
            history.diagnostic("Sending " + type)
        }
        if let rtc {
            if !rtc.send(event) { finish("Couldn’t deliver a Live event. Session closed.") }
            return
        }
        guard let ws = socket else { return }
        let packet = event["type"] as? String == "session.input_audio.append"
        guard outbound.count < 24, let bytes = try? JSONSerialization.data(withJSONObject: event) else {
            finish("Connection too slow. Live stopped.")
            return
        }
        outbound.append((String(decoding: bytes, as: UTF8.self), packet))
        guard writer == nil else { return }
        let id = run
        writer = Task {
            do {
                while run == id, !outbound.isEmpty {
                    let (text, _) = outbound.removeFirst()
                    try await ws.send(.string(text))
                }
                if run == id { writer = nil }
            } catch {
                if run == id { transportFailed() }
            }
        }
    }

    private func transportFailed() {
        let statusCode = (socket?.response as? HTTPURLResponse)?.statusCode
        history.diagnostic("WebSocket closed · HTTP " + String(statusCode ?? 0))
        switch statusCode {
        case 401, 403: finish("Check the API key and GPT-Live project access.")
        case 429: finish("API rate or spending limit reached.")
        default: finish("Live disconnected. Final usage unconfirmed.")
        }
    }

    var canSubmitText: Bool {
        phase == .talking && !fromPhone && !working && command == nil && review == nil
    }

    @discardableResult func submitText(_ raw: String) -> Bool {
        guard canSubmitText, let message = LiveProtocol.typed(raw) else { return false }
        working = true
        cancelVoiceInput()
        directions.release()
        operationTurn = false
        transcriptReceived = nil
        noteRequest(raw)
        history.add(.user, raw)
        lastHeard = 0
        lastSpoken = 0
        delegatedReply = false
        voiceCaption = ""
        fallbackReply = !spoken.isEmpty
        heard = String(raw.suffix(240))
        send(message)
        if phase == .talking { send(LiveProtocol.event("response.create")) }
        return phase == .talking
    }

    func setTextMode(_ value: Bool) {
        guard !fromPhone, !changingMic, textMode != value else { return }
        if phase == .idle {
            textMode = value
            UserDefaults.standard.set(value, forKey: "live.textMode")
            return
        }
        guard phase == .talking else { return }
        if value {
            cancelVoiceInput()
            directions.invalidateDecision()
            voiceMuted = muted
            audio.muted = true
            rtc?.setMuted(true)
            outbound.removeAll { $0.1 }
            audio.stop()
            applyMode(true)
        } else {
            // Text calls can start without microphone access or any local audio graph.
            let id = run
            changingMic = true
            opening = Task {
                defer {
                    if self.run == id { self.changingMic = false; self.opening = nil }
                }
                let allowed = await AVCaptureDevice.requestAccess(for: .audio)
                guard run == id, phase == .talking, !Task.isCancelled else { return }
                guard allowed else { status = "Allow microphone access to use voice."; return }
                if rtc == nil {
                    do { try await openAudio(id) }
                    catch {
                        if run == id { status = "Check your audio settings to use voice." }
                        return
                    }
                }
                guard run == id, phase == .talking, !Task.isCancelled else { return }
                applyMode(false)
            }
        }
    }

    private func applyMode(_ value: Bool) {
        UserDefaults.standard.set(value, forKey: "live.textMode")
        compactHandoff = false
        textMode = value
        muted = value || voiceMuted
        audio.quietReplies = value || quietReplies
        rtc?.quietReplies = value || quietReplies
        audio.muted = muted
        status = idleStatus
        history.add(.session, value ? "Text mode" : "Voice mode")
        if !value { rtc?.setMuted(muted) }
    }

    func toggleMute() {
        guard phase == .talking, !changingMic, !textMode, !fromPhone else { return }
        let event = LiveProtocol.event(muted ? "session.input_audio.unmute" : "session.input_audio.mute")
        changingMic = true
        cancelVoiceInput()
        directions.invalidateDecision()
        muteID = event["event_id"] as? String
        rtc?.setMuted(true)
        audio.muted = true
        outbound.removeAll { $0.1 }
        muteTimer = Task {
            do { try await Task.sleep(for: .seconds(5)) } catch { return }
            stop("Couldn’t confirm microphone state.")
        }
        send(event)
    }

    private func beginTalking() {
        // Retire the handshake timeout even when no call timer is requested.
        deadline?.cancel()
        deadline = nil
        since = .now
        callTimer = LiveCallTimer(rawValue: UserDefaults.standard.integer(forKey: LiveCallTimer.key)) ?? .unlimited
        phase = .talking
        status = idleStatus
        history.connected()
        if let message = pendingHandoff {
            pendingHandoff = nil
            if !submitText(message) { status = "Couldn’t send the handoff." }
        }
        observeDesktop()
        lastHeard = 0
        lastSpoken = 0
        delegatedReply = false
        voiceCaption = ""
        history.diagnostic("Call timer · " + callTimer.label)
        if let seconds = callTimer.seconds {
            arm(seconds) { self.stop("Live ended at your \(self.callTimer.rawValue)-minute timer.") }
        }
    }

    private func observeDesktop() {
        if wire.desktop {
            desktop.diagnostic = { [weak self] in self?.history.diagnostic($0) }
            desktop.onInteraction = { LiveWorkspace.shared.expireDrawing() }
            desktop.watchInput(includeMotion: handsFree) { [weak self] in
                self?.requestedSite = nil
                self?.directions.invalidateDecision()
                self?.stopAutoplay()
                guard let self, self.phase == .talking, let review = self.review, review.preview != nil else { return }
                self.decide(review.id, allow: false, source: "manual input")
            }
        }
        if wire.desktop && history.enabled {
            let workspace = NSWorkspace.shared
            history.app(workspace.frontmostApplication?.localizedName)
            let id = run
            appObserver = workspace.notificationCenter.addObserver(forName: NSWorkspace.didActivateApplicationNotification,
                object: nil, queue: .main) { [weak self] notification in
                let name = (notification.userInfo?[NSWorkspace.applicationUserInfoKey] as? NSRunningApplication)?.localizedName
                MainActor.assumeIsolated {
                    guard let self, self.run == id, self.phase == .talking, !self.offscreen else { return }
                    self.history.app(name)
                }
            }
        }
    }

    private func cancelVoiceInput() {
        requestedSite = nil
        shortcutTask?.cancel()
        shortcutTask = nil
        cancelArrows()
    }

    private func cancelArrows() {
        stopAutoplay()
        arrowTask?.cancel()
        arrowTask = nil
        pendingArrows.removeAll()
    }

    // Only the local Hands-free voice path can take this shortcut. Another
    // word, a real tool, a mode change or manual input invalidates the plan.
    private func scheduleShortcut(_ shortcut: LiveDirections.Shortcut, received: ContinuousClock.Instant) {
        let id = run
        let revision = desktop.activity.revision
        let click = shortcut == .clickHere && wire.videoInput ? desktop.pointerClick() : nil
        if shortcut == .newNote || shortcut == .switchApp || shortcut.hover != nil { desktop.beginVideoTurn() }
        shortcutTask = Task {
            let delay = wire.behavior.speed.isFast ? 300 : 480
            do { try await Task.sleep(for: .milliseconds(delay)) } catch { return }
            shortcutTask = nil
            guard run == id, phase == .talking, !fromPhone, handsFree, wire.desktop,
                  !changingMic, !muted, !textMode, review == nil, command == nil,
                  desktop.activity.revision == revision, !desktop.userBusy, desktopReady,
                  directions.shortcut == shortcut else { return }
            var localInput: JSON?
            if let hover = shortcut.hover {
                guard wire.videoInput, let label = desktop.prepareVideoInput(hover) else { return }
                history.add(.approval, "Hands-free · " + label)
                localInput = hover
            }
            if shortcut == .clickHere {
                guard let action = click?() else { return }
                localInput = action
                history.add(.approval, "Hands-free · Click at pointer")
            }
            if shortcut == .newNote || shortcut == .switchApp {
                let action = shortcut == .newNote ? LiveDesktop.newNote : LiveDesktop.switchApp
                guard let label = desktop.prepareVideoInput(action, notesOnly: shortcut == .newNote) else { return }
                history.add(.approval, "Hands-free · " + label)
            }
            if shortcut.tab {
                guard let front = NSWorkspace.shared.frontmostApplication else { return }
                let next = shortcut == .nextTab || shortcut == .optionDown
                let keys = shortcut == .optionDown || shortcut == .optionUp
                    ? LiveHistory.TabShortcut.optionArrows.keys(next: next)
                    : tabKeys(next: next, app: front.localizedName ?? "")
                let action: JSON = ["type": "keypress", "keys": keys]
                guard let label = desktop.prepareTab(action, in: front.processIdentifier) else { return }
                history.add(.approval, "Hands-free · " + label)
                localInput = action
            }
            directions.claim()
            operationTurn = true
            transcriptReceived = nil
            if let pending = responseStart {
                directions.retire(pending.delegation)
                responseStart = nil
            }
            working = true
            desktopCommand = true
            dismissOffer()
            history.add(.action, "Voice shortcut · " + shortcut.rawValue)
            command = Task {
                guard run == id, !Task.isCancelled else { return }
                let outcome = await runShortcut(shortcut, localInput: localInput)
                let result = outcome.text
                guard run == id, phase == .talking, !Task.isCancelled else { return }
                command = nil
                working = responseStart != nil
                history.diagnostic("Voice shortcut · " + shortcut.rawValue + " · " +
                                   String(milliseconds(since: received)) + " ms since last fragment")
                if outcome.silent {
                    history.add(.result, result)
                } else {
                    history.add(.assistant, result)
                    spoken = result
                    fallbackReply = true
                }
                let speak = !quietReplies && shortcut == .storage
                send(LiveProtocol.event(speak ? "session.commentary.append" : "session.thinking.append",
                    ["delegation_id": NSNull(), "content": result]))
            }
        }
    }

    private func runShortcut(_ shortcut: LiveDirections.Shortcut, localInput: JSON?) async -> (text: String, silent: Bool) {
        switch shortcut {
        case .notes:
            let url = URL(fileURLWithPath: "/System/Applications/Notes.app")
            guard Bundle(url: url)?.bundleIdentifier == "com.apple.Notes",
                  !ScreenPrivacy.current.blocked("com.apple.Notes") else { return ("Notes unavailable.", false) }
            desktop.discard()
            return (try? await activate(url)) == true ? ("Notes opened.", true) : ("Couldn’t open Notes.", false)
        case .switchApp:
            do {
                try await desktop.execute([LiveDesktop.switchApp])
                return ("Command+Tab dispatched. Never repeat.", true)
            } catch { return ("Couldn’t verify the app switch.", false) }
        case .newNote:
            do {
                try await desktop.execute([LiveDesktop.newNote])
                return ("New note shortcut sent. Never repeat. Use write_text for the title.", true)
            } catch { return ("Couldn’t verify the new note.", false) }
        case .hoverLeft, .hoverRight, .hoverTop, .hoverBottom:
            guard let action = localInput else { return ("Hover paused.", false) }
            do {
                try await desktop.execute([action])
                return ("Hover sent to the app window. Verify the result on video.", true)
            } catch { return ("Couldn’t verify the hover.", false) }
        case .clickHere:
            guard let action = localInput else { return ("Click paused.", false) }
            do {
                try await desktop.execute([action])
                return ("Click dispatched. Never repeat.", true)
            } catch { return ("Couldn’t verify the click.", false) }
        case .nextTab, .previousTab, .optionDown, .optionUp:
            guard let action = localInput else { return ("Tab shortcut paused.", false) }
            do {
                try await desktop.execute([action])
                history.add(.result, "Tab shortcut dispatched")
                return ("Tab shortcut sent.", true)
            } catch { return ("Tab change unverified.", false) }
        case .storage:
            let home = FileManager.default.homeDirectoryForCurrentUser
            guard let bytes = try? home.resourceValues(forKeys: [.volumeAvailableCapacityKey]).volumeAvailableCapacity
            else { return ("I couldn’t read the available disk space.", false) }
            return (ByteCountFormatter.string(fromByteCount: Int64(bytes), countStyle: .file) + " free on your Mac.", false)
        case .browser, .google, .open2048:
            guard !desktop.userBusy, desktopReady else { return ("Browser request paused.", false) }
            desktop.discard()
            let page: URL? = switch shortcut {
            case .google: URL(string: "https://www.google.com/")
            case .open2048: URL(string: "https://play2048.co/")
            default: nil
            }
            let destination = page == nil ? LiveApp.destination(nil) :
                LiveApp.pageBrowser(front: NSWorkspace.shared.frontmostApplication)
            guard let browser = destination, !LiveApp.isPasswords(browser) else {
                return ("I couldn’t find a browser.", false)
            }
            guard (try? await activate(browser, page: page)) == true else {
                return ("I couldn’t confirm the browser opened.", false)
            }
            if shortcut == .open2048 { return ("Sent 2048 to your browser.", true) }
            return (page == nil ? "Browser opened." : "Sent Google to your browser.", true)
        }
    }

    // A missing backend event must not keep the composer disabled forever.
    // Time only the wait for a response, never review or local execution.
    private func beginResponse(_ id: String) {
        if let prior = responseStart, prior.delegation != id {
            expiredDelegations.insert(prior.delegation)
            history.diagnostic("New task superseded pending response")
        }
        if wire.desktop, !fromPhone {
            operationTurn = true
            if writtenReplies { fallbackReply = !spoken.isEmpty }
            else if !fallbackReply, !spoken.isEmpty, voiceCaption.hasPrefix(spoken) { spoken = "" }
            voiceCaption = ""
        }
        if wire.videoInput && handsFree && responseStart?.delegation != id { desktop.beginVideoTurn() }
        firstDeltaSeen = false
        responseStart = (id, .now)
    }

    private func watchResponse() {
        responseTimer?.cancel()
        responseTimer = nil
        guard let pending = responseStart else { return }
        let seconds = wire.behavior.speed.isFast ? 20 : 60
        responseProgress = .now
        responseTimer = Task { [weak self] in
            let timeout = Duration.seconds(seconds)
            var remaining = timeout
            while remaining > .zero {
                do { try await Task.sleep(for: remaining) } catch { return }
                guard let self, self.responseStart?.time == pending.time else { return }
                remaining = timeout - self.responseProgress.duration(to: .now)
            }
            self?.expireResponse(started: pending.time)
        }
    }

    private func expireResponse(started: ContinuousClock.Instant) {
        guard phase == .talking, let pending = responseStart, pending.time == started,
              command == nil, review == nil else { return }
        expiredDelegations.insert(pending.delegation)
        responseStart = nil
        working = false
        desktop.discard()
        history.diagnostic("Backend response timed out · " + String(milliseconds(since: started)) + " ms")
        spoken = "The request timed out. You can try again."
        fallbackReply = true
        history.add(.error, spoken)
    }

    private func stopAutoplay() {
        guard let autoplay else { return }
        autoplay.cancel()
        self.autoplay = nil
        if phase == .talking { status = idleStatus }
    }

    // One explicit caller instruction, one verified web surface. Never let a
    // model call, page text or the name of the game alone start this loop.
    private func scheduleAutoplay(_ focus: LiveDesktop.GameFocus) {
        let id = run, revision = desktop.activity.revision
        autoplay = Task {
            defer { if run == id && !Task.isCancelled { stopAutoplay() } }
            // Let a correction or a trailing condition cancel the request.
            do { try await Task.sleep(for: .milliseconds(350)) } catch { return }
            @MainActor func ready() -> Bool {
                !Task.isCancelled && run == id && phase == .talking && handsFree && wire.desktop &&
                    !textMode && !muted && !changingMic && command == nil && review == nil &&
                    !desktop.userBusy && desktop.activity.revision == revision && desktopReady
            }
            guard ready(), directions.requestsAutoplay else { return }
            directions.claim()
            operationTurn = true
            transcriptReceived = nil
            if let pending = responseStart {
                directions.retire(pending.delegation)
                responseStart = nil
                working = false
            }
            snapshotTimer?.cancel()
            desktop.discard()
            status = "Playing 2048"
            heard = ""
            spoken = ""
            history.add(.action, "Play 2048 locally")
            var moves = [String]()
            let started = ContinuousClock.now
            defer {
                if run == id {
                    history.add(.result, "2048 keys sent · " + moves.joined(separator: " "))
                    history.diagnostic("2048 · \(moves.count) keys in \(milliseconds(since: started)) ms")
                }
            }
            var last: [Int]?
            var attempts = 0
            while ready(), moves.count < 120, started.duration(to: .now) < .seconds(30) {
                do {
                    let image = try await desktop.gameImage(focus, stream: rtc?.gameFrame)
                    guard ready() else { return }
                    let sample = await Task.detached(priority: .userInitiated) { LiveBoard.read(image) }.value
                    guard ready() else { return }
                    guard let board = sample,
                          last.map({ LiveBoard.follows(board, after: $0, move: moves.last ?? "") }) ?? true else {
                        attempts += 1
                        if attempts >= 4 {
                            spoken = moves.isEmpty ? "Show the full 2048 board and try again." : "Paused. I couldn’t verify the board."
                            fallbackReply = true
                            return
                        }
                        try await Task.sleep(for: .milliseconds(40))
                        continue
                    }
                    guard let key = LiveBoard.move(board) else { return }
                    let batch: [JSON] = [["type":"keypress", "keys":[key]]]
                    guard desktop.prepareWebArrows(batch, gamePage: LiveDirections.gamePage, matching: focus) != nil,
                          ready() else { return }
                    try await desktop.execute(batch, localDirections: true)
                    moves.append(key)
                    last = board
                    attempts = 0
                    try await Task.sleep(for: .milliseconds(100))
                } catch { return }
            }
        }
    }

    private func handleDirections(_ event: JSON) -> Bool {
        guard handsFree, wire.desktop, !textMode, !muted, !changingMic else { return false }
        let received = ContinuousClock.now
        let previous = directions.revision
        let moves = directions.receive(event, at: received)
        if directions.revision != previous {
            noteRequest(directions.currentRequest)
            stopAutoplay()
            shortcutTask?.cancel()
            shortcutTask = nil
            if directions.requestsAutoplay, command == nil, review == nil, arrowTask == nil,
               !desktop.userBusy, let focus = desktop.gameFocus() {
                scheduleAutoplay(focus)
                return true
            }
            if !fromPhone, command == nil, review == nil, let shortcut = directions.shortcut {
                scheduleShortcut(shortcut, received: received)
            }
        }
        guard !moves.isEmpty else {
            if !directions.ownsTurn { cancelArrows() }
            return directions.ownsTurn
        }
        return queueDirections(moves, received: received)
    }

    private func queueDirections(_ moves: [String], received: ContinuousClock.Instant) -> Bool {
        guard command == nil, review == nil, !desktop.userBusy else { return directions.ownsTurn }
        guard pendingArrows.count + moves.count <= 8 else {
            history.diagnostic("Game input queue full")
            return directions.ownsTurn
        }
        pendingArrows += moves
        if arrowTask != nil { return true }
        guard let batch = prepareDirections() else {
            let reason = desktop.arrowBlock ?? .focus
            history.diagnostic("Voice arrows skipped · " + reason.rawValue)
            if reason == .dialog || reason == .control {
                directions.claim()
                gameHint(reason)
                return true
            }
            directions.release()
            return false
        }
        directions.claim()
        snapshotTimer?.cancel()
        heard = ""
        spoken = ""
        fallbackReply = false
        let id = run
        let revision = desktop.activity.revision
        arrowTask = Task {
            defer {
                if run == id && !Task.isCancelled { arrowTask = nil; pendingArrows.removeAll() }
            }
            var next: [JSON]? = batch
            while let actions = next, run == id, phase == .talking, !Task.isCancelled,
                  desktop.activity.revision == revision, !desktop.userBusy {
                do {
                    try await desktop.execute(actions, localDirections: true)
                    guard run == id, !Task.isCancelled else { return }
                    let ms = milliseconds(since: received)
                    history.diagnostic("Voice arrow queue · " + String(ms) + " ms since first transcript")
                    history.add(.result, "Game keys dispatched · " + String(actions.count))
                } catch {
                    if run == id { history.diagnostic("Game input interrupted · no replay") }
                    return
                }
                next = prepareDirections()
            }
        }
        return true
    }

    private func gameHint(_ reason: LiveDesktop.ArrowBlock) {
        let hint = reason == .dialog
            ? "A dialog is covering 2048. Close it to keep playing."
            : "Click the 2048 board, then say the move again."
        history.add(.result, hint)
        spoken = hint
        fallbackReply = true
        if !fromPhone {
            send(LiveProtocol.event(quietReplies ? "session.thinking.append" : "session.commentary.append",
                                    ["delegation_id": NSNull(), "content": hint]))
        }
    }

    private func prepareDirections() -> [JSON]? {
        guard !pendingArrows.isEmpty else { return nil }
        let actions = pendingArrows.map { ["type": "keypress", "keys": [$0]] as JSON }
        pendingArrows.removeAll()
        guard let label = desktop.prepareWebArrows(actions, gamePage: LiveDirections.gamePage) else { return nil }
        history.add(.action, "Voice arrows · " + label)
        return actions
    }

    private func handle(_ event: JSON) {
        guard let type = event["type"] as? String else { return }
        if type == "session.closed" {
            let expired = event["reason"] as? String == "expired"
            let message = expired ? "OpenAI’s session expired. Start Live again to continue." : "Live ended."
            finish(finishMessage.isEmpty ? message : finishMessage)
            return
        }
        guard phase != .closing else { return }
        if type == "session.input_transcript.delta" || type == "session.output_transcript.delta" {
            history.transcript(type == "session.input_transcript.delta" ? .user : .assistant, event: event)
        }
        if type == "error" {
            let error = event["error"] as? JSON ?? [:]
            let failure = LiveProtocol.failure(error, after: lastOutbound)
            history.diagnostic(failure.summary)
            history.add(.error, failure.detail)
            if phase == .connecting, error["code"] as? String == "internal_error" {
                stop("OpenAI couldn’t start Live. Try again in a moment.")
                return
            }
            stop(failure.summary)
            return
        }
        if type == "session.started", phase == .connecting {
            beginTalking()
            if rtc == nil && !fromPhone { audio.muted = textMode || muted }
            return
        }
        guard phase == .talking else { return }
        switch type {
        case "session.input_audio.muted", "session.input_audio.unmuted":
            guard changingMic, let muteID, event["client_event_id"] as? String == muteID,
                  type == (muted ? "session.input_audio.unmuted" : "session.input_audio.muted") else { return }
            muteTimer?.cancel()
            muted.toggle()
            history.add(.session, muted ? "Microphone muted" : "Microphone resumed")
            rtc?.setMuted(muted)
            audio.muted = muted
            changingMic = false
            status = idleStatus
        case "session.output_audio.delta":
            if let value = event["delta"] as? String, let data = Data(base64Encoded: value) { audio.play(data) }
        case "decision.event":
            guard handsFree, wire.desktop, wire.behavior.quickDecisions, !textMode, !muted, !changingMic,
                  command == nil, !working, !desktop.userBusy, let move = directions.decision(event) else { return }
            if queueDirections([move], received: .now) { history.diagnostic("Decisions · local game move") }
        case "session.input_transcript.delta":
            if let delta = event["delta"] as? String, !delta.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
                transcriptReceived = .now
                operationTurn = false
            }
            delegatedReply = false
            voiceCaption = ""
            interruptArrows(event)
            if handleDirections(event) { return }
            // The mic can produce a new fragment while the user is still
            // reading. Keep the answer until a real replacement arrives.
            if writtenReplies, !spoken.isEmpty { fallbackReply = true }
            if let start = event["start_ms"] as? Int, start - lastHeard > 1500 { heard = "" }
            lastHeard = event["end_ms"] as? Int ?? lastHeard
            heard = String((heard + (event["delta"] as? String ?? "")).suffix(240))
            if !handsFree { terminalRequired = LiveProtocol.requiresTerminal(heard) }
        case "session.output_transcript.delta":
            if directions.ownsTurn || (delegatedReply && (textMode || writtenReplies)) { return }
            if wire.desktop && !fromPhone && (operationTurn || (working && !textMode)) { return }
            if let start = event["start_ms"] as? Int, start - lastSpoken > 1500 { voiceCaption = "" }
            lastSpoken = event["end_ms"] as? Int ?? lastSpoken
            voiceCaption = String((voiceCaption + (event["delta"] as? String ?? "")).suffix(360))
            let caption = LiveProtocol.visibleReply(voiceCaption, streaming: true)
            guard !caption.isEmpty else {
                // A later fragment can complete an acknowledgment. Remove its
                // partial caption without clearing an unrelated written answer.
                if !fallbackReply, !spoken.isEmpty, voiceCaption.hasPrefix(spoken) { spoken = "" }
                return
            }
            if offscreen { taskReply = "" }
            fallbackReply = false
            spoken = caption
        case "session.delegation.created":
            if directions.owns(event) { return }
            if shortcutTask == nil && autoplay == nil { directions.invalidateDecision() }
            if let id = (event["delegation"] as? JSON)?["id"] as? String ?? event["delegation_id"] as? String {
                if expiredDelegations.contains(id) { return }
                if let time = transcriptReceived {
                    firstToolPending = (id, time)
                    history.diagnostic("Last transcript receipt to delegation · " + String(milliseconds(since: time)) + " ms")
                    transcriptReceived = nil
                }
                delegationStart = (id, .now)
                beginResponse(id)
            }
            history.diagnostic("Delegation created")
            working = true
        case "response.event":
            do {
                let body = event["event"] as? JSON ?? [:]
                let nested = body["type"] as? String
                let delegation = event["delegation_id"] as? String
                let expired = delegation.map(expiredDelegations.contains) ?? false
                if expired || directions.owns(event) {
                    // Neither a late response nor a delegated replay of a
                    // local command can move focus or finish a newer task.
                    if let id = wire.retireCall(body),
                       let result = try? LiveProtocol.result(id, fields: ["status":
                            expired ? "Task expired. Do not retry." : "Handled locally. End this turn silently. Do not retry."]) {
                        history.diagnostic(expired ? "Ignored late tool after timeout" : "Ignored delegated replay of local input")
                        send(result)
                        if !expired && !working && phase == .talking { send(LiveProtocol.event("response.create")) }
                    }
                    return
                }
                if let delegation { previewDrawing(body, delegation: delegation) }
                if responseStart?.delegation == delegation, nested?.hasSuffix(".delta") == true {
                    responseProgress = .now
                    if !firstDeltaSeen, let responseStart {
                        firstDeltaSeen = true
                        history.diagnostic("Response start to first delta · \(milliseconds(since: responseStart.time)) ms")
                    }
                }
                if let nested, ["response.created", "response.completed", "response.failed", "response.cancelled",
                                "response.incomplete", "response.output_item.done"].contains(nested) {
                    history.diagnostic(nested)
                }
                if nested == "response.output_item.done", let item = body["item"] as? JSON,
                   item["type"] as? String == "message", let parts = item["content"] as? [JSON] {
                    let raw = parts.compactMap { $0["text"] as? String }.joined()
                    let text = item["phase"] as? String == "commentary" ? "" : LiveProtocol.visibleReply(raw)
                    if offscreen && !text.isEmpty { taskReply = String(text.prefix(3000)) }
                    if textMode || writtenReplies, !text.isEmpty, spoken.isEmpty || fallbackReply {
                        spoken = text
                        delegatedReply = true
                        fallbackReply = true
                    }
                    if !raw.isEmpty { history.add(.result, "Delegated reply\n" + raw) }
                }
                if nested == "response.output_item.added", let item = body["item"] as? JSON,
                   let kind = item["type"] as? String, ["function_call", "reasoning", "message"].contains(kind) {
                    history.diagnostic("Output started · " + kind)
                }
                if nested == "response.completed", let tier = (body["response"] as? JSON)?["service_tier"] as? String,
                   ["fast", "priority", "default", "flex", "auto"].contains(tier) {
                    history.diagnostic("Processing tier · " + tier)
                }
                if nested == "response.completed", let response = body["response"] as? JSON,
                   let usage = response["usage"] as? JSON, let input = usage["input_tokens"] as? Int,
                   let output = usage["output_tokens"] as? Int {
                    let cached = (usage["input_tokens_details"] as? JSON)?["cached_tokens"] as? Int ?? 0
                    let reasoning = (usage["output_tokens_details"] as? JSON)?["reasoning_tokens"] as? Int ?? 0
                    history.diagnostic("Tokens · input \(input) cached \(cached) output \(output) reasoning \(reasoning)")
                }
                if nested == "response.created" {
                    if let start = delegationStart, start.id == delegation {
                        history.diagnostic("Delegation to response start · \(milliseconds(since: start.time)) ms")
                        delegationStart = nil
                    }
                    if let pendingContinuation, pendingContinuation.delegation == delegation {
                        history.diagnostic("Tool result to next response · " + String(milliseconds(since: pendingContinuation.sent)) + " ms")
                    }
                    pendingContinuation = nil
                    working = true
                    if let delegation { beginResponse(delegation) }
                }
                if nested == "response.completed", responseStart?.delegation == delegation {
                    responseStart = nil
                    if command == nil { working = false }
                }
                if nested == "response.cancelled" || nested == "response.incomplete" {
                    if let delegation { expiredDelegations.insert(delegation) }
                    if responseStart?.delegation == delegation {
                        responseStart = nil
                        working = command != nil
                        if command == nil { desktop.discard() }
                    }
                    history.diagnostic("Delegated turn ended · still listening")
                    return
                }
                if nested == "response.failed" {
                    if let response = body["response"] as? JSON, let error = response["error"] as? JSON {
                        let failure = LiveProtocol.failure(error, after: lastOutbound)
                        history.diagnostic(failure.summary)
                        history.add(.error, failure.detail)
                        stop(failure.summary)
                    } else { stop("The delegated request stopped.") }
                    return
                }
                defer {
                    if nested == "response.output_item.done", let delegation, responseStart?.delegation == delegation {
                        discardDrawingPreview()
                    }
                }
                if let call = try wire.call(event) {
                    if case .canvas(let id, _) = call, canvasStream?.callID == id,
                       responseStart?.delegation == delegation, command == nil {
                        // Hand the preview to process() without blanking it between frames.
                        canvasStream = nil
                    }
                    if let timing = firstToolPending, timing.id == delegation {
                        history.diagnostic("Last transcript receipt to first tool · " + String(milliseconds(since: timing.transcript)) + " ms")
                        firstToolPending = nil
                    }
                    if let responseStart, responseStart.delegation == event["delegation_id"] as? String {
                        history.diagnostic("Response start to tool request · " + String(milliseconds(since: responseStart.time)) + " ms")
                    }
                    responseStart = nil
                    if case .desktop(let id, _, let actions) = call, let delegation,
                       actions.allSatisfy(LiveDesktop.plainArrow) {
                        if interruptedArrows.contains(delegation) {
                            recoverTool(id, reason: "Arrow sequence cancelled by caller. Stop this task. Do not retry.")
                            return
                        }
                        if arrowDelegation != delegation { redirectWords = "" }
                        arrowDelegation = delegation
                    } else if case .desktop(_, 0, _) = call {
                        // A refreshed game frame still belongs to the same loop.
                        if delegation != arrowDelegation { arrowDelegation = nil }
                    } else { arrowDelegation = nil }
                    dispatch(call, delegation: delegation)
                }
            } catch LiveProtocol.Failure.repeatedView(let id, let first) {
                // Keep the last frame valid for a corrected action. Never
                // capture, wait for the mouse, or refresh the expiry here.
                responseStart = nil
                working = command != nil
                history.diagnostic("Repeated view request blocked")
                if let result = try? LiveProtocol.result(id, fields: ["error":
                    "Already refreshed. Act on the last frame now or state the concrete blocker. No more refreshes."]) {
                    send(result)
                    if first { send(LiveProtocol.event("response.create")) }
                }
                if !first, let delegation = event["delegation_id"] as? String {
                    expiredDelegations.insert(delegation)
                    if command == nil {
                        desktop.discard()
                        spoken = "I couldn’t identify the target. No further input sent."
                        fallbackReply = true
                        history.add(.error, spoken)
                    }
                }
            } catch LiveProtocol.Failure.taskLimit(let id, let first) {
                // Return each result once. Allow a final summary, but never
                // keep requesting continuations from a runaway delegation.
                responseStart = nil
                working = command != nil
                if command == nil { desktop.discard() }
                let reason = "This task reached its step limit. No action was taken. Stop this task, summarize progress and wait for a new request."
                if first {
                    history.diagnostic("Paused task after " + String(LiveProtocol.maxTaskCalls) + " tool calls")
                    history.add(.result, "Long task paused. Live is still listening.")
                }
                if let result = try? LiveProtocol.result(id, fields: ["error": reason]) {
                    send(result)
                    if first { send(LiveProtocol.event("response.create")) }
                }
            } catch LiveProtocol.Failure.safety { stop("Safety check required. Complete this step manually.") }
              catch {
                  // Only respond once to a complete, validated function call.
                  // Do not echo arbitrary arguments or execute a partial action.
                  guard let id = wire.rejectedFunctionID, command == nil else {
                      stop("Invalid tool event. Live stopped.")
                      return
                  }
                  if wire.videoInput {
                      recoverTool(id, reason: "No input dispatched. Correct the arguments. Use frame_id 0 on live video. For a shortcut use one keypress with all modifiers and one key.")
                      return
                  }
                  recoverTool(id, reason: wire.desktop
                      ? "No input dispatched. Correct the arguments. For shortcuts request screenshot alone with frame_id 0, then keypress with all modifiers and one key on the returned frame."
                      : "Unsupported tool or arguments. No action was taken. Do not repeat this call.")
              }
        default: break
        }
    }

    private func recoverTool(_ id: String, reason: String) {
        desktop.discard()
        history.add(.error, reason)
        history.diagnostic("Tool rejected · session kept open")
        guard let result = try? LiveProtocol.result(id, fields: ["error": reason]) else { return }
        send(result)
        if phase == .talking { send(LiveProtocol.event("response.create")) }
    }

    private func dispatch(_ call: LiveProtocol.Call, delegation: String?) {
        guard command == nil else { stop("Concurrent desktop requests blocked."); return }
        stopAutoplay()
        let id = run
        working = true
        directions.invalidateDecision()
        let requested = ContinuousClock.now
        shortcutTask?.cancel()
        shortcutTask = nil
        lastToolNeedsDesktop = call.needsMacScreen != nil
        desktopCommand = lastToolNeedsDesktop && !offscreen
        if desktopCommand { dismissOffer() }
        if !fromPhone && !lastToolNeedsDesktop {
            taskActivity = Array((taskActivity + [call.activity]).suffix(5))
            needsDesktop = false
        }
        toolNumber += 1
        history.diagnostic("Tool requested · " + call.toolName)
        if case .desktop(_, let frame, let actions) = call {
            // parseFunction only accepts known action names. Do not copy
            // key names, arguments, URLs or model-supplied labels here.
            let kinds = actions.compactMap { $0["type"] as? String }.joined(separator: ",")
            history.diagnostic("Tool #\(toolNumber) · frame \(frame) · \(kinds)")
        } else {
            history.diagnostic("Tool #\(toolNumber) · " + call.toolName)
        }
        history.add(.action, call.activity)
        command = Task {
            switch call {
            case .write: writing = true
            case .desktop(_, _, let actions): writing = actions.contains { $0["type"] as? String == "type" }
            default: break
            }
            defer { if run == id { writing = false } }
            do {
                guard run == id, !Task.isCancelled else { return }
                history.diagnostic("Tool queue · \(milliseconds(since: requested)) ms")
                let result = try await process(call)
                guard run == id, phase == .talking, !Task.isCancelled else { return }
                command = nil
                history.diagnostic("Tool returned · " + call.toolName + " · " + String(milliseconds(since: requested)) + " ms including review")
                pendingContinuation = delegation.map { ($0, .now) }
                send(result)
                send(LiveProtocol.event("response.create"))
            } catch {
                if run == id, phase == .talking {
                    history.diagnostic("Tool failed · " + call.toolName + " · \(milliseconds(since: requested)) ms")
                    if case .desktop(let callID, _, _) = call,
                       LiveShortcuts.shared.desktopActive, CGPreflightScreenCaptureAccess(),
                       AXIsProcessTrusted(), !Task.isCancelled {
                        command = nil
                        let detail = (error as? LocalizedError)?.errorDescription ?? "Unsupported desktop input."
                        recoverTool(callID, reason: detail + " Outcome unverified. Do not repeat the action.")
                    } else {
                        stop((error as? LocalizedError)?.errorDescription ?? "The requested action couldn’t be verified.")
                    }
                }
            }
        }
    }

    private func waitForUser() async throws {
        if desktop.userBusy {
            status = "Your turn"
            let wait = ContinuousClock.now
            let session = run
            defer {
                if run == session, phase == .talking {
                    history.diagnostic("Manual input wait · \(milliseconds(since: wait)) ms")
                    status = idleStatus
                }
            }
            while desktop.userBusy {
                try await Task.sleep(for: .milliseconds(90))
            }
        }
        try Task.checkCancellation()
        guard phase == .talking else { throw CancellationError() }
    }

    private func process(_ call: LiveProtocol.Call) async throws -> JSON {
        try Task.checkCancellation()
        // Respect an explicit execution method even if the model proposes
        // launching a different app. A new caller request replaces it.
        if terminalRequired, let id = call.needsMacScreen {
            history.diagnostic("Terminal method unavailable · no desktop input")
            return try LiveProtocol.result(id, fields: ["applied": false,
                "reason": "Shell commands are unavailable. Stop and tell the caller once. Do not substitute another app."])
        }
        if offscreen, let id = call.needsMacScreen {
            needsDesktop = true
            history.add(.result, "Mac input and capture paused")
            let tools = fromPhone ? "update_canvas or read-only tools" : "browse_workspace for known public pages, update_canvas or read-only tools"
            return try LiveProtocol.result(id, fields: ["applied": false,
                "reason": "Separate screen. No Mac access. Continue the same goal with \(tools). If a Mac app is required, explain briefly and wait. Do not retry."])
        }
        switch call {
        case .iPhone(let id, let input):
            guard let device = iPhone, wire.controlsIPhone, !fromPhone, phase == .talking else { throw CancellationError() }
            if input["action"] as? String != "observe" && !device.handsFree {
                let (title, detail, preview) = try device.review(input)
                guard await confirm(title, detail, button: "Allow once", preview: preview) else {
                    return try LiveProtocol.result(id, fields: ["applied":false, "reason":"Declined. Stop and never retry."])
                }
            }
            try Task.checkCancellation()
            guard iPhone === device, phase == .talking else { throw CancellationError() }
            return try await device.perform(input, id: id)
        case .desktop(let id, let frameID, let requested):
            var actions = requested
            let front = NSWorkspace.shared.frontmostApplication
            let kind = requested.first?["type"] as? String
            if kind == "open_site" {
                guard wire.videoInput, !fromPhone, handsFree, desktopReady, !desktop.userBusy,
                      let host = requested.first?["host"] as? String,
                      siteExpires > .now, let page = requestedSite, host.lowercased() == page.host,
                      let browser = LiveApp.pageBrowser(front: front),
                      let bundle = Bundle(url: browser)?.bundleIdentifier,
                      !ScreenPrivacy.current.blocked(bundle), !LiveApp.isPasswords(browser) else {
                    return try LiveProtocol.result(id, fields: ["applied": false, "reason":
                        "No matching new-tab request or browser available. Do not retry open_site."])
                }
                requestedSite = nil
                desktop.discard()
                let opened = (try? await activate(browser, page: page)) == true
                history.add(.result, opened ? "Sent site to browser" : "Browser activation unverified")
                return try LiveProtocol.result(id, fields: ["activated": opened, "note":
                    "Navigation requested. Never open a duplicate tab. Verify on live video."])
            }
            // Only route the app's own Settings command. Never inject
            // model keystrokes into our windows or the control overlay.
            if wire.videoInput, !fromPhone, handsFree, front?.processIdentifier == getpid(),
               desktopReady, !desktop.userBusy, !desktop.interrupted,
               frameID == 0 || (frameID == snapshotID && (desktop.expires ?? .now) > .now),
               requested.count == 1, kind == "keypress", requested[0].count == 2,
               let keys = requested[0]["keys"] as? [String], keys.count == 2,
               ["command", "cmd"].contains(keys[0].lowercased()), [",", "comma"].contains(keys[1].lowercased()) {
                desktop.discard()
                ScubadiveHome.shared.show(.settings)
                history.add(.result, "Opened Scubadive settings")
                return try LiveProtocol.result(id, fields: ["applied": true, "opened": "Scubadive settings"])
            }
            // A nonactivating overlay can leave Scubadive frontmost while the
            // video shows another app. No input has been attempted at this point.
            if front?.processIdentifier == getpid(), requested.contains(where: {
                ["keypress", "type", "next_tab", "previous_tab"].contains($0["type"] as? String ?? "")
            }) {
                desktop.discard()
                history.diagnostic("Keyboard focus on Scubadive · no input sent")
                return try LiveProtocol.result(id, fields: ["applied": false, "reason":
                    "Scubadive has keyboard focus. No input sent. For a browser task call open_browser now, or open_app for the requested app. Verify focus and continue the original goal."])
            }
            let semanticTab = kind == "next_tab" || kind == "previous_tab"
            if semanticTab {
                actions = [["type": "keypress", "keys": tabKeys(next: kind == "next_tab", app: front?.localizedName ?? "")]]
            }
            // A standalone wait requests a fresh view without desktop input.
            let wait = actions.count == 1 && actions[0].count == 1 && actions[0]["type"] as? String == "wait"
            // A video refresh already waits for a new post-request
            // stream sample. Avoid adding half a second on top of it.
            let fastVideo = wire.videoInput && rtc != nil && wire.behavior.speed.isFast
            if wait && !wire.videoInput { try await Task.sleep(for: .milliseconds(500)) }
            // Stream coordinates need a current, independently verified target.
            // Otherwise return a fresh image without dispatching the proposal.
            var takeover = desktop.interrupted || desktop.userBusy
            var applied = false
            let current = frameID > 0 && frameID == snapshotID && (desktop.expires ?? .now) > .now
            if !current && frameID > 0 { history.diagnostic("Stale target · refreshed without input") }
            let arrows = !actions.isEmpty && actions.allSatisfy(LiveDesktop.plainArrow)
            var direct: String?
            if frameID == 0, !takeover, usesTargetChecks, actions.count == 1,
               LiveDesktop.tabKey(actions[0]), let pid = front?.processIdentifier {
                direct = desktop.prepareTab(actions[0], in: pid)
            }
            if arrows && !takeover && usesTargetChecks && (frameID == 0 || current) {
                // A numbered snapshot still needs its own review path.
                // Probe focus without replacing the snapshot in that case.
                let label = desktop.prepareWebArrows(actions, validateOnly: current)
                if desktop.arrowBlock == .dialog || desktop.arrowBlock == .control {
                    desktop.discard()
                    history.add(.result, "Game input blocked by a dialog or focused control")
                    return try LiveProtocol.result(id, fields: ["applied":false,
                        "reason":"A dialog or field has focus in 2048. No arrow sent. Do not replay this move. Preserve progress unless the caller explicitly asks for a new game."])
                }
                if !current { direct = label }
            }
            if wire.videoInput, handsFree, rtc != nil, frameID == 0, direct == nil, !takeover,
               !semanticTab, !wait, kind != "screenshot", actions.count == 1 {
                let start = ContinuousClock.now
                direct = desktop.prepareVideoInput(actions[0])
                let route = direct == nil ? "refresh without input" : "direct"
                history.diagnostic("Video target · " + route + " · " + String(milliseconds(since: start)) + " ms")
            }
            if (current || direct != nil) && !takeover {
                do {
                    if arrows && arrowDelegation == nil {
                        return try LiveProtocol.result(id, fields: ["applied":false, "reason":"Task changed. Stop."])
                    }
                    if let direct {
                        snapshotTimer?.cancel()
                        history.add(.approval, wire.behavior.approvals.label + " · " + direct)
                    } else if try await !reviewActions(actions, requireBrowser: semanticTab) {
                        desktop.discard()
                        return try LiveProtocol.result(id, fields: ["approved": false, "applied": false,
                            "reason": "Not approved. Stop this task. Do not retry or use a different tool."])
                    }
                    LiveAnnotation.clear()
                    let dispatch = ContinuousClock.now
                    try await desktop.execute(actions)
                    history.diagnostic("Desktop dispatch · " + String(milliseconds(since: dispatch)) + " ms")
                    applied = true
                    history.add(.result, "Desktop input dispatched")
                    if direct != nil, wire.videoInput, !desktop.userBusy, kind == "keypress",
                       let keys = actions.first?["keys"] as? [String],
                       Set(keys.map { $0.lowercased() }) == Set(["command", "n"]),
                       front?.bundleIdentifier == "com.apple.Notes" {
                        return try LiveProtocol.result(id, fields: ["applied": true,
                            "note":"New note shortcut dispatched. Never repeat. Use write_text directly for the requested title."])
                    }
                    if direct != nil && arrows && !wire.videoInput && !desktop.userBusy {
                        return try LiveProtocol.result(id, fields: ["applied": true, "keys_dispatched": actions.count,
                            "note": "Requested arrow keys dispatched. Do not replay. Request a fresh frame only if further visual work is required."])
                    }
                    // Let the UI respond before requesting the next stream frame.
                    let settle: Int
                    switch actions.last?["type"] as? String {
                    case "move", "point_visual": settle = 0
                    case "hover": settle = 450 // Allow tooltips to appear after dispatch.
                    case "keypress" where arrows && wire.videoInput: settle = 35
                    default: settle = rtc == nil ? 160 : 70
                    }
                    if settle > 0 {
                        let settling = ContinuousClock.now
                        try await Task.sleep(for: .milliseconds(settle))
                        history.diagnostic("UI settling · \(milliseconds(since: settling)) ms")
                    }
                } catch let change as LiveDesktop.TargetChanged where direct != nil && wire.videoInput && actions.count == 1 {
                    // Nothing was posted. Return the updated view in this
                    // same result, without a model round trip to ask for it.
                    history.diagnostic("Target changed before dispatch · " + change.reason)
                    desktop.discard()
                } catch is LiveDesktop.Takeover {
                    takeover = true
                }
            }
            takeover = takeover || desktop.userBusy
            if takeover {
                history.diagnostic("Desktop · manual takeover")
                desktop.discard()
            }
            guard let limit = rtc?.jpegLimit ?? (controllingPhone != nil ? 512 * 1024 : nil) else {
                throw LiveProtocol.Failure.invalid
            }
            let data: Data
            while true {
                try await waitForUser()
                status = "Sharing a primary screen snapshot"
                do {
                    data = try await desktop.screenshot(jpegLimit: limit, compact: fastVideo, streamFrame: rtc?.freshFrame)
                    break
                } catch is LiveDesktop.Takeover {
                    takeover = true
                }
            }
            try Task.checkCancellation()
            if takeover { history.add(.result, "Manual input · refreshed screen before continuing") }
            history.diagnostic("Snapshot JPEG bytes " + String(data.count))
            history.add(.result, "Primary screen snapshot prepared")
            scheduleExpiry()
            status = idleStatus
            guard let size = desktop.pixelSize else { throw LiveProtocol.Failure.invalid }
            snapshotID += 1
            history.diagnostic("Frame #\(snapshotID) · \(size.width)x\(size.height) · applied \(applied) · takeover \(takeover)")
            return LiveProtocol.result(id, jpeg: data, frameID: snapshotID,
                                       width: size.width, height: size.height, applied: applied, takeover: takeover,
                                       refreshed: wait && wire.videoInput)
        case .annotate(let id, let note):
            guard !fromPhone, wire.desktop else { throw LiveProtocol.Failure.invalid }
            if note.isEmpty {
                LiveAnnotation.clear()
            } else if note.frameID == 0 && wire.videoInput {
                guard !ScreenPrivacy.current.blocked(NSWorkspace.shared.frontmostApplication?.bundleIdentifier),
                      (try? note.draw(width: 1000, height: 1000)) != nil else {
                    return try LiveProtocol.result(id, fields: ["displayed": false, "error": "Target unavailable."])
                }
            } else {
                guard note.frameID == snapshotID, (try? desktop.draw(note)) != nil else {
                    history.add(.result, "Annotation skipped · refresh the screen")
                    return try LiveProtocol.result(id, fields: ["displayed": false, "error": "Get a fresh screenshot and check the target."])
                }
            }
            history.add(.result, note.isEmpty ? "Annotations cleared" : "Screen marked for 10 seconds")
            return try LiveProtocol.result(id, fields: ["displayed": !note.isEmpty, "cleared": note.isEmpty])
        case .write(let id, let text):
            guard !ScreenPrivacy.current.blocked(NSWorkspace.shared.frontmostApplication?.bundleIdentifier) else {
                return try LiveProtocol.result(id, fields: ["inserted": false, "error": "App hidden from Live."])
            }
            do {
                let revision = desktop.activity.revision
                let busy = desktop.userBusy || desktop.interrupted
                try await waitForUser()
                if busy { throw LiveDesktop.Takeover() }
                let edit = try LiveWriting.prepare(text)
                let allowed = try await allowRoutineOrReview(usesTargetChecks ? edit.isHandsFreeInsertion : edit.isPlainInsertion, edit.title, edit.detail, button: "Insert text")
                try Task.checkCancellation()
                guard allowed else {
                    return try LiveProtocol.result(id, fields: ["approved": false, "inserted": false])
                }
                if !handsFree { try await Task.sleep(for: .milliseconds(150)) }
                guard revision == desktop.activity.revision else { throw LiveDesktop.Takeover() }
                let verified = try edit.insert()
                desktop.discard()
                history.add(verified ? .result : .error, verified ? "Text insertion verified" : "Could not verify insertion")
                if verified { return try LiveProtocol.result(id, fields: ["approved": true, "inserted": true]) }
                return try LiveProtocol.result(id, fields: ["approved": true, "error": "Insertion unverified. Ask the user to check. Never repeat the edit."])
            } catch is CancellationError {
                throw CancellationError()
            } catch is LiveDesktop.Takeover {
                desktop.discard()
                return try LiveProtocol.result(id, fields: ["inserted": false,
                    "reason": "Manual input changed focus. Get a fresh screenshot and verify the intended editor before continuing."])
            } catch {
                history.add(.error, (error as? LocalizedError)?.errorDescription ?? "Cannot verify the editor.")
                return try LiveProtocol.result(id, fields: ["inserted": false,
                    "error": (error as? LocalizedError)?.errorDescription ?? "Cannot verify the editor."])
            }
        case .openBrowser(let id):
            return try await launch(nil, id: id)
        case .openApp(let id, let app):
            return try await launch(app, id: id)
        case .captureControls(let id):
            guard !fromPhone, phase == .talking, !offscreen, iPhone == nil,
                  let image = try await LiveHUD.shared.captureControls() else {
                return try LiveProtocol.result(id, fields: ["copied": false, "reason": "Call controls unavailable. Do not retry with shortcuts."])
            }
            try Task.checkCancellation()
            let copied = LiveHUD.copyControls(image, to: .general)
            return try LiveProtocol.result(id, fields: ["copied": copied])
        case .captions(let id, let change):
            guard !fromPhone else { return try LiveProtocol.result(id, fields: ["applied": false]) }
            captionStyle.apply(change)
            LiveHUD.shared.position()
            return try LiveProtocol.result(id, fields: ["applied": true, "size": captionStyle.size,
                                                       "x": captionStyle.x, "y": captionStyle.y])
        case .canvas(let id, let update):
            defer { LiveWorkspace.shared.cancelPreview() }
            desktop.discard()
            let workspace = LiveWorkspace.shared
            let previous = liveCanvas?.document
            guard let canvas = try? update.composed(over: previous == workspace.canvas ? previous : nil) else {
                return try LiveProtocol.result(id, fields: ["displayed": false,
                    "error": "Use the same current title to append or start a new page. Limit 96 marks and 16 KiB per page."])
            }
            liveCanvas = (UUID(), canvas)
            workspace.present(canvas, appending: update.append)
            let detail = canvas.drawing.isEmpty ? "" : "Drawing · \(canvas.drawing.count) marks"
            history.add(.result, ([canvas.title, canvas.text, detail] + canvas.items).filter { !$0.isEmpty }.joined(separator: "\n"))
            return try LiveProtocol.result(id, fields: ["updated": true, "displayed": workspace.canvasVisible,
                                                       "marks": canvas.drawing.count])
        case .canvasVisibility(let id, let visible):
            let workspace = LiveWorkspace.shared
            guard let liveCanvas, workspace.canvas == liveCanvas.document else {
                return try LiveProtocol.result(id, fields: ["error": "No current call drawing or note."])
            }
            if visible { workspace.resumeCanvas() }
            else if workspace.displayingDrawing { workspace.expireDrawing() }
            else { workspace.hide() }
            return try LiveProtocol.result(id, fields: ["displayed": workspace.canvasVisible])
        case .browse(let id, let arguments):
            guard !fromPhone, allowBrowsing || offscreen else {
                return try LiveProtocol.result(id, fields: ["error": "Reader disabled on primary screen. Do not retry."])
            }
            if let url = try LiveBrowser.preview(arguments) {
                let approved: Bool
                if offscreen && !allowBrowsing {
                    approved = await confirm("Visit in Scubadive’s reader?", url, button: "Visit once")
                } else {
                    approved = try await allowRoutineOrReview(false, "Visit in Scubadive’s browser?", url, button: "Visit once")
                }
                guard approved else {
                    return try LiveProtocol.result(id, fields: ["approved": false])
                }
            }
            try Task.checkCancellation()
            desktop.discard()
            let browser = LiveWorkspace.shared.browse()
            do {
                let fields = try await browser.run(arguments)
                try Task.checkCancellation()
                if offscreen { LiveWorkspace.shared.refreshReader() }
                history.add(.result, "Workspace request completed")
                return try LiveProtocol.result(id, fields: fields)
            } catch {
                history.add(.error, "Workspace page unavailable")
                return try LiveProtocol.result(id, fields: ["error": "Page unavailable. Ask the user before retrying."])
            }
        case .direct(let id, let request):
            guard !fromPhone || (request.availableFromPhone && activePair != nil) else {
                return try LiveProtocol.result(id, fields: ["error": "Unavailable from phone. Stop."])
            }
            if let detail = request.reviewDetail {
                guard await confirm(request.activity + "?", detail, button: "Allow once") else {
                    return try LiveProtocol.result(id, fields: ["approved": false, "reason": "Denied. Stop."])
                }
            }
            try Task.checkCancellation()
            guard LiveShortcuts.shared.desktopActive else { throw CancellationError() }
            if request.reviewDetail != nil { desktop.discard() }
            let fields = try await request.run(approved: true)
            try Task.checkCancellation()
            history.add(.result, fields["error"] == nil ? "Direct Mac tool finished" : "Mac tool unavailable")
            return try LiveProtocol.result(id, fields: fields)
        case .google(let id, let request):
            guard wire.google, LiveGoogle.sources.contains(request.source),
                  !fromPhone || LiveGoogle.phoneEnabled(activePair),
                  await confirm(request.summary + "?", request.preview, button: "Share once"),
                  !fromPhone || LiveGoogle.phoneEnabled(activePair) else {
                return try LiveProtocol.result(id, fields: ["approved": false, "reason": "Not approved. Stop."])
            }
            try Task.checkCancellation()
            do {
                let fields = try await LiveGoogle.run(request)
                try Task.checkCancellation()
                history.add(.result, request.summary + " completed")
                return try LiveProtocol.result(id, fields: fields)
            } catch is CancellationError { throw CancellationError() }
            catch {
                history.add(.error, "Google read unavailable")
                return try LiveProtocol.result(id, fields: ["error": "Check Google in Live settings. Do not retry."])
            }
        case .find(let id, let query):
            guard memoryAvailable else { return try LiveProtocol.result(id, fields: ["available": false]) }
            let recent = wire.recall && UserDefaults.standard.bool(forKey: LiveMemory.recallKey)
                ? history.recallCandidates() : []
            let matches = memory.lookup(query, recent: recent + contextHints())
            history.add(.result, "Memory matches · " + String(matches.count))
            return try LiveProtocol.result(id, fields: ["memories": matches])
        case .remember(let id, let text):
            guard memoryAvailable else { return try LiveProtocol.result(id, fields: ["available": false]) }
            if memory.contains(text) {
                history.add(.result, "Already remembered")
                return try LiveProtocol.result(id, fields: ["saved": true])
            }
            guard memory.notes.count < LiveMemory.capacity else {
                history.add(.result, "Task memory full")
                return try LiveProtocol.result(id, fields: ["saved": false, "reason": "Task memory full. Forget a memory in Live settings first."])
            }
            let save = await confirm("Remember this on your Mac?", text, button: "Save on Mac")
            try Task.checkCancellation()
            if save && memoryAvailable {
                var edited = memory
                edited.add(text)
                guard persist(edited) else { return try LiveProtocol.result(id, fields: ["saved": false]) }
                history.add(.result, "Memory saved")
            }
            return try LiveProtocol.result(id, fields: ["saved": save && memoryAvailable])
        }
    }

    private func scheduleExpiry() {
        snapshotTimer?.cancel()
        guard let expires = desktop.expires else { return }
        snapshotTimer = Task {
            do { try await ContinuousClock().sleep(until: expires, tolerance: nil) } catch { return }
            guard !Task.isCancelled, desktop.expires == expires else { return }
            desktop.discard()
            if let review, review.preview != nil { decide(review.id, allow: false, source: "timeout") }
        }
    }

    private func allowRoutineOrReview(_ eligible: Bool, _ title: String, _ detail: String,
                                      button: String, preview: LiveDesktop.Preview? = nil) async throws -> Bool {
        try Task.checkCancellation()
        guard phase == .talking else { throw CancellationError() }
        if wire.behavior.approvals.permits(eligible, fromPhone: fromPhone, desktop: wire.desktop, phoneHandsFree: wire.behavior.phoneHandsFree) {
            history.add(.approval, (wire.behavior.approvals.label + " · ") + (preview?.labels ?? button))
            return true
        }
        return await confirm(title, detail, button: button, preview: preview)
    }

    private func launch(_ app: LiveApp?, id: String) async throws -> JSON {
        try await waitForUser()
        desktop.discard()
        guard let url = LiveApp.destination(app) else {
            history.add(.result, "No unique installed application found")
            return try LiveProtocol.result(id, fields: ["opened": false, "error":
                "No unique installed app name matched. Inspect Spotlight for a matching application. Never launch a file or web result."])
        }
        let name = url.deletingPathExtension().lastPathComponent
        if LiveApp.isPasswords(url) {
            guard !fromPhone, url.path == "/System/Applications/Passwords.app",
                  await confirm("Open Passwords privately?",
                                "Live will end first. For Wi-Fi, choose Wi-Fi in the sidebar, then the current network at the top.",
                                button: "End Live and open"),
                  phase == .talking, !Task.isCancelled, LiveShortcuts.shared.desktopActive,
                  LiveApp.destination(app) == url else {
                return try LiveProtocol.result(id, fields: ["opened": false, "approved": false,
                    "reason": "Private access requires the Mac owner. Stop and do not retry."])
            }
            // session.close detaches screen and audio synchronously. No
            // screenshot or function result follows this local handoff.
            history.add(.result, "Ending Live for private access to Passwords")
            stop()
            NSWorkspace.shared.openApplication(at: url, configuration: .init()) { _, error in
                if error != nil {
                    Task { @MainActor in
                        guard self.phase == .idle || self.phase == .closing else { return }
                        self.status = "Open Passwords on your Mac to finish."
                    }
                }
            }
            throw CancellationError()
        }
        let builtIn = url.path.hasPrefix("/System/Applications/") || url.path == "/System/Library/CoreServices/Finder.app"
        let ordinary = url.path.hasPrefix("/Applications/") ||
            url.path.hasPrefix(FileManager.default.homeDirectoryForCurrentUser.appendingPathComponent("Applications").path + "/")
        let allowed = try await allowRoutineOrReview(app == nil || builtIn || (usesTargetChecks && ordinary),
            app == nil ? "Open your default browser?" : "Open " + name + "?",
            app == nil ? "This brings the app forward. Its previous windows may reopen." :
                url.path + "\nIts previous windows may reopen.",
            button: app == nil ? "Open browser" : "Open app")
        try Task.checkCancellation()
        var opened = false
        if allowed {
            try await waitForUser()
            guard phase == .talking, LiveShortcuts.shared.desktopActive else { throw CancellationError() }
            guard LiveApp.destination(app) == url else {
                return try LiveProtocol.result(id, fields: ["opened": false, "error": "App changed. Stop this task."])
            }
            opened = (try? await activate(url)) == true
            try Task.checkCancellation()
            history.add(opened ? .result : .error, opened ? "Opened " + name : "Could not open " + name)
        }
        return try LiveProtocol.result(id, fields: ["approved": allowed, "opened": opened])
    }

    private func activate(_ url: URL, page: URL? = nil) async throws -> Bool {
        try Task.checkCancellation()
        guard phase == .talking, LiveShortcuts.shared.desktopActive else { throw CancellationError() }
        let configuration = NSWorkspace.OpenConfiguration()
        configuration.activates = true
        let launched: NSRunningApplication
        if let page {
            launched = try await NSWorkspace.shared.open([page], withApplicationAt: url, configuration: configuration)
        } else {
            launched = try await NSWorkspace.shared.openApplication(at: url, configuration: configuration)
        }
        try Task.checkCancellation()
        // LaunchServices can return before the app comes to the front.
        if !launched.isActive && !launched.isTerminated && LiveShortcuts.shared.desktopActive && !desktop.userBusy {
            _ = launched.activate(options: [])
        }
        for _ in 0..<30 where !launched.isActive && !launched.isTerminated {
            guard phase == .talking, LiveShortcuts.shared.desktopActive, !desktop.userBusy else { return false }
            try await Task.sleep(for: .milliseconds(50))
        }
        guard phase == .talking, LiveShortcuts.shared.desktopActive, launched.isActive, !launched.isTerminated else { return false }
        history.app(launched.localizedName)
        return true
    }

    private func reviewActions(_ actions: [JSON], requireBrowser: Bool = false) async throws -> Bool {
        guard let preview = try desktop.preview(actions) else { return false }
        // preview consumes the JPEG before we can bind input to an AX target.
        if requireBrowser { try desktop.bindBrowserTab(actions) }
        let navigation = wire.behavior.permitsNavigation(actions)
        // Prefer native Accessibility actions when available. Hands-free
        // also permits the validated event path used by manual approvals.
        let native = usesTargetChecks && !navigation && (requireBrowser || desktop.permitsHandsFree(actions))
        let automatic = navigation || native || handsFree
        let reviewing = ContinuousClock.now
        let allowed = try await allowRoutineOrReview(automatic,
            "Allow these Mac actions?", preview.labels, button: "Allow once", preview: preview)
        try Task.checkCancellation()
        snapshotTimer?.cancel()
        // A visible approval panel needs time to relinquish focus. Local
        // automatic actions have no panel and can begin immediately.
        if allowed && !automatic { try await Task.sleep(for: .milliseconds(150)) }
        let stage = automatic ? "Automatic review" : "User review"
        history.diagnostic("\(stage) · \(milliseconds(since: reviewing)) ms")
        if desktop.interrupted && (allowed || reviewInterrupted) { throw LiveDesktop.Takeover() }
        return allowed
    }

    private var reviewInterrupted = false

    private func confirm(_ title: String, _ detail: String, button: String,
                         preview: LiveDesktop.Preview? = nil) async -> Bool {
        reviewInterrupted = false
        history.add(.approval, iPhone != nil || ["Visit once", "Share once"].contains(button) ? title : title + "\n" + detail)
        return await withCheckedContinuation { continuation in
            decision = continuation
            review = Review(title: title, detail: detail, approve: button, preview: preview)
        }
    }

    func decide(_ id: UUID, allow: Bool, source: String = "Mac") {
        guard let current = review, current.id == id else { return }
        let expired = current.preview.map { $0.expires <= .now } ?? false
        let accepted = allow && !expired && phase == .talking
        reviewInterrupted = source == "manual input"
        let outcome = source == "new request" ? "Task changed" : reviewInterrupted ? "Manual takeover" : phase != .talking ? "Cancelled" : expired ? "Approval expired" :
            (accepted ? "Approved" : "Declined") + " on " + source
        history.add(.approval, outcome + " · " + current.approve)
        history.diagnostic(outcome)
        review = nil
        let pending = decision
        decision = nil
        pending?.resume(returning: accepted)
    }

    private func stopLocal() {
        deviceExpiry?.cancel()
        deviceExpiry = nil
        iPhone?.stop()
        iPhone = nil
        offerTimer?.cancel()
        offerTimer = nil
        offered = false
        taskScreen = .here
        taskActivity = []
        taskReply = ""
        needsDesktop = false
        lastToolNeedsDesktop = false
        pendingHandoff = nil
        compactHandoff = false
        writing = false
        phonePairID = nil
        responseStart = nil
        pendingContinuation = nil
        transcriptReceived = nil
        firstToolPending = nil
        toolNumber = 0
        delegationStart = nil
        operationTurn = false
        terminalRequired = false
        cancelVoiceInput()
        expiredDelegations.removeAll()
        requestedSite = nil
        arrowDelegation = nil
        interruptedArrows.removeAll()
        redirectWords = ""
        redirectEnd = 0
        directions = LiveDirections()
        cancelStandby()
        if let appObserver { NSWorkspace.shared.notificationCenter.removeObserver(appObserver) }
        appObserver = nil
        snapshotTimer?.cancel()
        snapshotTimer = nil
        phoneDeadline?.cancel()
        phoneDeadline = nil
        controllingPhone = nil
        phoneEventIDs.removeAll()
        sentPreview = nil
        liveCanvas = nil
        captionStyle = CaptionStyle()
        phoneScreen.discard()
        working = false
        LiveHUD.shared.hide()
        LiveWorkspace.shared.endCall()
        LiveAnnotation.clear()
        desktop.endSession()
        audio.stop()
        command?.cancel()
        command = nil
        if let review { decide(review.id, allow: false) }
        opening?.cancel()
        muteTimer?.cancel()
        outbound.removeAll()
        heard = ""
        spoken = ""
        fallbackReply = false
        allowDesktop = Self.defaultScreen
        allowBrowsing = false
    }

    func stop(_ message: String = "") {
        guard phase != .idle, phase != .closing else { return }
        if phase != .talking { finish(message); return }
        phase = .closing
        finishMessage = message
        status = "Ending Live…"
        if let peer = rtc {
            send(LiveProtocol.event("session.close"))
            // A failed send already finished the session. A successful send
            // must not hold the next call hostage to the server's reply.
            guard phase == .closing, rtc === peer else { return }
            rtc = nil
            peer.drainClose()
            history.diagnostic("Local media stopped · awaiting close in background")
            finish(message)
            // A normal Stop can be followed by a shortcut start with no hover.
            // Prepare once. Never activate or renew a session in the background.
            if message.isEmpty { prepareScreenCall() }
        } else {
            stopLocal()
            arm(15) { self.finish("Live stopped. Final usage unconfirmed.") }
            send(LiveProtocol.event("session.close"))
        }
    }

    func finish(_ message: String = "") {
        let source = memoryAvailable && history.sessions.first?.ended == nil ? history.sessions.first : nil
        run = UUID()
        phase = .idle
        stopLocal()
        deadline?.cancel()
        rtc?.close()
        rtc = nil
        reader?.cancel()
        writer?.cancel()
        writer = nil
        socket?.cancel(with: .normalClosure, reason: nil)
        socket = nil
        network?.invalidateAndCancel()
        network = nil
        muteID = nil
        muted = false
        textMode = UserDefaults.standard.bool(forKey: "live.textMode")
        changingMic = false
        history.finish(message)
        if let source { learn(source) }
        status = message
        if !message.isEmpty && message != "Live ended." { ScubadiveHome.shared.show(.live) }
    }
}

// The phone owns the media connection. Only this process holds the API key,
// handles tool calls or injects input. Camera-only calls never get this path.
extension LiveSession {
    private var desktopReady: Bool {
        LiveShortcuts.shared.desktopActive && AXIsProcessTrusted() && CGPreflightScreenCaptureAccess()
    }

    func configurePhone(_ phone: PhoneLive) {
        // Keep the configuration used for the offer if preferences change during negotiation.
        var offeredBehavior = LiveBehavior()
        var offeredWire: LiveProtocol?
        var offeredPair: String?
        phone.macSession = { [weak self, weak phone] handsFree in
            guard let self, self.phase == .idle, self.desktopReady else { return nil }
            offeredBehavior = LiveBehavior.local().forPhone(handsFree: handsFree)
            guard let secret = phone?.trustedKey() else { return nil }
            let pairID = PhoneLive.pairID(secret)
            offeredPair = pairID
            let memory = self.storeReady && self.allowMemory && UserDefaults.standard.string(forKey: LiveMemory.phoneKey) == pairID
            offeredWire = LiveProtocol(desktop: true, memory: memory, behavior: offeredBehavior, phoneMemory: memory,
                                       google: LiveGoogle.phoneEnabled(pairID),
                                       recall: !self.contextApps.isEmpty || (self.history.enabled && UserDefaults.standard.bool(forKey: LiveMemory.recallKey)))
            return offeredWire?.phoneOffer()
        }
        phone.macAttach = { [weak self, weak phone] key, sessionID in
            guard let self, let phone, self.phase == .idle, self.desktopReady,
                  let url = LiveProtocol.sideband(sessionID), let config = offeredWire,
                  let secret = phone.trustedKey(), offeredPair == PhoneLive.pairID(secret) else { return false }
            self.phonePairID = offeredPair
            offeredWire = nil
            offeredPair = nil
            self.history.start(screen: true, phone: true)
            self.phoneFrames = 0
            self.workspaceID = UUID()
            self.lastOutbound = ""
            self.cancelStandby()
            self.controllingPhone = phone
            self.textMode = false
            self.run = UUID()
            self.wire = config
            self.memory = LiveMemory(self.memory.notes)
            self.history.add(.approval, "Phone action reviews · " + offeredBehavior.approvals.label)
            self.history.diagnostic(offeredBehavior.modelDiagnostic)
            self.desktop = LiveDesktop()
            self.snapshotID = 0
            self.phoneScreen = LiveDesktop()
            self.finishMessage = ""
            self.allowDesktop = true
            self.phase = .connecting
            self.status = "Connecting iPhone…"
            ScubadiveHome.shared.returnToBubble()
            LiveHUD.shared.show()
            self.connect(key, id: self.run, attached: url)
            self.watchPhone(seconds: 35)
            return true
        }
        phone.macDisconnect = { [weak self, weak phone] in
            guard let self, let phone, self.controllingPhone === phone else { return }
            self.stop()
        }
        phone.macControl = { [weak self, weak phone] message in
            guard let self, let phone, self.controllingPhone === phone,
                  self.phase == .connecting || self.phase == .talking else { return ["status": 410] }
            guard self.desktopReady else { self.stop(); return ["status": 410] }
            return await self.phoneRequest(message)
        }
    }

    private func watchPhone(seconds: Int) {
        phoneDeadline?.cancel()
        let id = run
        phoneDeadline = Task {
            do { try await Task.sleep(for: .seconds(seconds)) } catch { return }
            if run == id, controllingPhone != nil { stop() }
        }
    }

    private func phoneRequest(_ message: JSON) async -> JSON {
        switch message["path"] as? String {
        case "/live/end":
            stop()
            return ["status": 204]
        case "/live/workspace":
            guard fromPhone, activePair != nil, canMoveTask,
                  message["workspaceID"] as? String == workspaceID.uuidString,
                  let away = message["away"] as? Bool, away != offscreen else { return ["status": 409] }
            if away { moveTask() } else { bringTaskHere() }
            return ["status": away == offscreen ? 204 : 409]
        case "/live/review":
            var result: JSON = ["status": 200, "workspaceID": workspaceID.uuidString,
                                "away": offscreen, "canSwitch": offscreen ? canBringBack : canMoveTask]
            if let review {
                result["review"] = ["nonce": review.id.uuidString, "text": review.title + "\n" + review.detail,
                                    "approve": review.approve, "preview": review.preview != nil] as JSON
            }
            // Only mirror this call's page. Acknowledge by revision, not by
            // sending once: a large review can defer delivery of the drawing.
            let knownID = (message["knownCanvasID"] as? String).flatMap { UUID(uuidString: $0) }
            if let liveCanvas, LiveWorkspace.shared.canvas == liveCanvas.document {
                if knownID != liveCanvas.id {
                    result["canvasID"] = liveCanvas.id.uuidString
                    result["canvas"] = liveCanvas.document.phoneDocument
                }
            } else if knownID != nil {
                result["canvasCleared"] = true
            }
            return result
        case "/live/frame":
            // Keep the changing display independent of the frozen action frame.
            if offscreen {
                watchPhone(seconds: 15)
                return ["status": 204]
            }
            let id = run, requestedScreen = workspaceID
            let snapshot = try? await phoneScreen.screenshot(jpegLimit: 160 * 1024, forVideo: true)
            guard id == run, controllingPhone != nil else { return ["status": 410] }
            guard requestedScreen == workspaceID, !offscreen else { return ["status": 204] }
            guard let frame = snapshot, desktopReady else {
                if id == run { stop() }
                return ["status": 410]
            }
            phoneFrames += 1
            if phoneFrames == 1 || phoneFrames % 30 == 0 { history.diagnostic("Mac frames sent to phone · " + String(phoneFrames)) }
            watchPhone(seconds: 15)
            return ["status": 200, "jpeg": frame.base64EncodedString()]
        case "/live/preview", "/live/decision":
            guard let review, message["nonce"] as? String == review.id.uuidString else { return ["status": 409] }
            if message["path"] as? String == "/live/preview" {
                guard let preview = review.preview, preview.expires > .now, let data = preview.markedJPEG()
                else { return ["status": 409] }
                sentPreview = review.id
                return ["status": 200, "jpeg": data.base64EncodedString()]
            }
            guard let approved = message["approved"] as? Bool,
                  !approved || review.preview == nil || sentPreview == review.id else { return ["status": 403] }
            decide(review.id, allow: approved, source: "iPhone")
            return ["status": 204]
        default: return ["status": 400]
        }
    }
}
