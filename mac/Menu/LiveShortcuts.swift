import AppKit
import Carbon.HIToolbox
import SwiftUI
import Combine

enum LiveShortcut: String, CaseIterable, Codable {
    case start, handoff, mute, stop

    var title: String {
        switch self {
        case .start: return "Start or stop Live"
        case .handoff: return "Hand off at cursor"
        case .mute: return "Mute or unmute"
        case .stop: return "End Live"
        }
    }

    var standard: LiveKey {
        switch self {
        case .start: return LiveKey(kVK_Space, controlKey)
        case .handoff: return LiveKey(kVK_ANSI_S, controlKey)
        case .mute: return LiveKey(kVK_ANSI_M, controlKey | optionKey)
        case .stop: return LiveKey(kVK_Escape, controlKey | optionKey)
        }
    }
}

struct LiveKey: Hashable, Codable {
    let code: UInt32
    let modifiers: UInt32

    init(_ code: Int, _ modifiers: Int) {
        self.code = UInt32(code)
        self.modifiers = UInt32(modifiers)
    }

    init(_ event: NSEvent) {
        let flags = event.modifierFlags
        var bits = 0
        if flags.contains(.control) { bits |= controlKey }
        if flags.contains(.option) { bits |= optionKey }
        if flags.contains(.shift) { bits |= shiftKey }
        if flags.contains(.command) { bits |= cmdKey }
        self.init(Int(event.keyCode), bits)
    }

    private var name: String? {
        switch Int(code) {
        case kVK_Space: return "Space"
        case kVK_Escape: return "Esc"
        case kVK_Return: return "Return"
        case kVK_Delete: return "Delete"
        case kVK_Tab: return "Tab"
        case kVK_LeftArrow: return "←"
        case kVK_RightArrow: return "→"
        case kVK_DownArrow: return "↓"
        case kVK_UpArrow: return "↑"
        default: break
        }
        let functionKeys = [kVK_F1,kVK_F2,kVK_F3,kVK_F4,kVK_F5,kVK_F6,kVK_F7,kVK_F8,kVK_F9,kVK_F10,
                            kVK_F11,kVK_F12,kVK_F13,kVK_F14,kVK_F15,kVK_F16,kVK_F17,kVK_F18,kVK_F19,kVK_F20]
        if let index = functionKeys.firstIndex(of: Int(code)) { return "F\(index + 1)" }
        guard code < 128, let event = NSEvent.keyEvent(with: .keyDown, location: .zero, modifierFlags: [],
            timestamp: 0, windowNumber: 0, context: nil, characters: "", charactersIgnoringModifiers: "",
            isARepeat: false, keyCode: UInt16(code)),
            let text = event.characters(byApplyingModifiers: []), text.count == 1,
            text.unicodeScalars.allSatisfy({ !CharacterSet.controlCharacters.contains($0) && $0.properties.generalCategory != .privateUse })
        else { return nil }
        return text.uppercased()
    }

    var valid: Bool {
        modifiers & UInt32(controlKey | optionKey | cmdKey) != 0 &&
            modifiers & ~UInt32(controlKey | optionKey | cmdKey | shiftKey) == 0 && name != nil
    }

    var label: String {
        var prefix = ""
        for (flag, symbol) in [(controlKey, "⌃"), (optionKey, "⌥"), (shiftKey, "⇧"), (cmdKey, "⌘")] {
            if modifiers & UInt32(flag) != 0 { prefix += symbol }
        }
        return prefix + (name ?? "?")
    }
}

struct LiveBindings: Equatable {
    private static let key = "live.shortcuts.bindings"
    private var keys: [LiveShortcut: LiveKey] = [:]
    subscript(action: LiveShortcut) -> LiveKey { keys[action] ?? action.standard }

    init() {}
    init(defaults: UserDefaults) {
        if let data = defaults.data(forKey: Self.key),
           let saved = try? JSONDecoder().decode([LiveShortcut: LiveKey].self, from: data) {
            keys = saved
            let all = LiveShortcut.allCases.map { self[$0] }
            if !all.allSatisfy(\.valid) || Set(all).count != all.count { keys = [:] }
        } else {
            if defaults.bool(forKey: "live.shortcuts.alternateStart") { keys[.start] = LiveKey(kVK_Space, controlKey | optionKey) }
            if defaults.bool(forKey: "live.shortcuts.controlOptionS") { keys[.handoff] = LiveKey(kVK_ANSI_S, controlKey | optionKey) }
        }
    }

    func save(to defaults: UserDefaults) {
        if let data = try? JSONEncoder().encode(keys) { defaults.set(data, forKey: Self.key) }
    }

    mutating func assign(_ key: LiveKey, to action: LiveShortcut) -> String? {
        guard key.valid else { return "Include Control, Option or Command with a key." }
        if let other = LiveShortcut.allCases.first(where: { $0 != action && self[$0] == key }) {
            return "\(key.label) is already used for \(other.title)."
        }
        keys[action] = key
        return nil
    }
}

private let shortcutSignature: OSType = 0x53434456 // SCDV

// Carbon dispatches registered application hotkeys on the main event loop.
// Do not queue another task that could outlive a lock or a registration.
private func liveHotKeyHandler(_ next: EventHandlerCallRef?, _ event: EventRef?,
                               _ context: UnsafeMutableRawPointer?) -> OSStatus {
    guard Thread.isMainThread, let event else { return OSStatus(eventNotHandledErr) }
    var key = EventHotKeyID(signature: 0, id: 0)
    guard GetEventParameter(event, EventParamName(kEventParamDirectObject),
                            EventParamType(typeEventHotKeyID), nil,
                            numericCast(MemoryLayout<EventHotKeyID>.size), nil, &key) == noErr,
          key.signature == shortcutSignature else { return OSStatus(eventNotHandledErr) }
    let id = key.id
    let pressed = GetEventKind(event) == UInt32(kEventHotKeyPressed)
    return MainActor.assumeIsolated {
        LiveShortcuts.shared.handle(id, pressed: pressed)
    }
}

@MainActor final class LiveShortcuts: ObservableObject {
    static let shared = LiveShortcuts()
    private static let enabledKey = "live.shortcuts.enabled"

    @Published var enabled = UserDefaults.standard.bool(forKey: LiveShortcuts.enabledKey) {
        didSet {
            UserDefaults.standard.set(enabled, forKey: Self.enabledKey)
            update()
        }
    }
    @Published fileprivate private(set) var bindings = LiveBindings(defaults: .standard)
    @Published fileprivate private(set) var recording: LiveShortcut?
    @Published fileprivate private(set) var shortcutError = ""
    private var monitor: Any?
    private weak var recordingWindow: NSWindow?

    fileprivate func record(_ action: LiveShortcut) {
        let cancel = recording == action
        cancelRecording()
        shortcutError = ""
        guard !cancel, let window = NSApp.keyWindow else { return }
        recording = action
        recordingWindow = window
        // Only this app's active settings window gets a local monitor. It
        // never observes keys in other apps.
        monitor = NSEvent.addLocalMonitorForEvents(matching: [.keyDown, .leftMouseDown, .rightMouseDown]) { [weak self] event in
            let handled = MainActor.assumeIsolated {
                guard let self, self.recording != nil else { return false }
                guard event.type == .keyDown, self.recordingWindow?.isKeyWindow == true,
                      event.window === self.recordingWindow else {
                    self.cancelRecording()
                    return false
                }
                if !event.isARepeat { self.accept(LiveKey(event)) }
                return true
            }
            return handled ? nil : event
        }
    }

    fileprivate func cancelRecording() {
        recording = nil
        recordingWindow = nil
        if let monitor { NSEvent.removeMonitor(monitor); self.monitor = nil }
    }

    private func accept(_ key: LiveKey) {
        guard let action = recording else { return }
        cancelRecording()
        if key.code == UInt32(kVK_Escape) && key.modifiers == 0 { return }
        var edited = bindings
        if let error = edited.assign(key, to: action) { shortcutError = error; return }
        apply(edited)
    }

    fileprivate func reset() {
        cancelRecording()
        apply(LiveBindings())
    }

    private func apply(_ edited: LiveBindings) {
        shortcutError = ""
        // Probe new combinations before changing preferences, including
        // call-only keys that are currently inactive. Never claim a taken key.
        let active = Set(registrations.values.map { bindings[$0.0] })
        for action in LiveShortcut.allCases where edited[action] != bindings[action] {
            let key = edited[action]
            guard !active.contains(key) else { continue }
            serial &+= 1
            var ref: EventHotKeyRef?
            let id = EventHotKeyID(signature: shortcutSignature, id: serial)
            guard RegisterEventHotKey(key.code, key.modifiers, id, GetApplicationEventTarget(), 0, &ref) == noErr,
                  let ref else {
                shortcutError = "\(key.label) is unavailable. Try another shortcut."
                return
            }
            UnregisterEventHotKey(ref)
        }
        let previous = bindings
        bindings = edited
        update()
        if let blocked = unavailable.first(where: { edited[$0] != previous[$0] }) {
            bindings = previous
            update()
            shortcutError = "\(edited[blocked].label) is unavailable. Your previous shortcut is unchanged."
            return
        }
        edited.save(to: .standard)
    }

    @Published fileprivate private(set) var unavailable = Set<LiveShortcut>()
    private var phaseObserver: AnyCancellable?
    private var suspended = true
    private var handler: EventHandlerRef?
    var handoffAvailable: Bool { registrations.values.contains { $0.0 == .handoff } }
    var handoffKey: LiveKey { bindings[.handoff] }

    private var registrations: [UInt32: (LiveShortcut, EventHotKeyRef)] = [:]
    private var pressedIDs = Set<UInt32>()
    private var serial: UInt32 = 0
    private var wakeCheck: Task<Void, Never>?

    private init() {}

    var desktopActive: Bool {
        guard let session = CGSessionCopyCurrentDictionary() as? [String: Any] else { return false }
        let display = CGMainDisplayID()
        return session[kCGSessionOnConsoleKey] as? Bool == true
            && session["CGSSessionScreenIsLocked"] as? Bool != true
            && CGDisplayIsActive(display) != 0 && CGDisplayIsAsleep(display) == 0
    }

    func start() {
        guard !Session.shared.dryRun else { return }
        // Keep the start registration stable while a key is held. Defer changes
        // until after Carbon has finished dispatching the current key event.
        phaseObserver = LiveSession.shared.$phase
            .map { $0 != .idle }.removeDuplicates().dropFirst()
            .receive(on: RunLoop.main)
            .sink { [weak self] _ in
                guard let self, !self.suspended else { return }
                if self.desktopActive { self.register() } else { self.update() }
            }
        resume()
    }

    func suspend() {
        suspended = true
        unregister()
    }

    func resume() {
        guard !Session.shared.dryRun, suspended || registrations.isEmpty else { return }
        suspended = false
        update()
    }

    private func unregister() {
        cancelRecording()
        LiveHandoff.shared.dismiss()
        wakeCheck?.cancel()
        wakeCheck = nil
        for (_, ref) in registrations.values { UnregisterEventHotKey(ref) }
        registrations.removeAll()
        pressedIDs.removeAll()
        if let handler { RemoveEventHandler(handler) }
        handler = nil
        unavailable = []
    }

    fileprivate func update() {
        unregister()
        guard !suspended, !Session.shared.dryRun else { return }
        if desktopActive {
            register()
        } else {
            // A wake or unlock notification may precede the WindowServer change.
            wakeCheck = Task { [weak self] in
                for _ in 0..<12 {
                    do { try await Task.sleep(for: .milliseconds(500)) } catch { return }
                    guard let self, !self.suspended else { return }
                    if self.desktopActive { self.register(); return }
                }
            }
        }
    }

    private func register() {
        let target = GetApplicationEventTarget()
        let wanted = LiveShortcut.allCases.filter { action in
            switch action {
            case .start, .handoff: return enabled
            case .mute, .stop: return LiveSession.shared.phase != .idle
            }
        }
        for (id, binding) in registrations where !wanted.contains(binding.0) {
            UnregisterEventHotKey(binding.1)
            registrations.removeValue(forKey: id)
            pressedIDs.remove(id)
        }
        guard !wanted.isEmpty else { return }
        if handler == nil {
            var events = [kEventHotKeyPressed, kEventHotKeyReleased].map {
                EventTypeSpec(eventClass: OSType(kEventClassKeyboard), eventKind: UInt32($0))
            }
            let result = events.withUnsafeMutableBufferPointer { types in
                InstallEventHandler(target, liveHotKeyHandler, numericCast(types.count), types.baseAddress, nil, &handler)
            }
            guard result == noErr else {
                unavailable = Set(wanted)
                return
            }
        }
        var failed = unavailable.subtracting(wanted)
        for shortcut in wanted {
            if registrations.values.contains(where: { $0.0 == shortcut }) { continue }
            // Old events cannot match after suspend or a settings change.
            serial &+= 1
            let key = EventHotKeyID(signature: shortcutSignature, id: serial)
            let binding = bindings[shortcut]
            var ref: EventHotKeyRef?
            if RegisterEventHotKey(binding.code, binding.modifiers, key, target, 0, &ref) == noErr, let ref {
                registrations[serial] = (shortcut, ref)
            } else {
                failed.insert(shortcut)
            }
        }
        unavailable = failed
    }

    fileprivate func handle(_ id: UInt32, pressed: Bool) -> OSStatus {
        guard !suspended, let (action, _) = registrations[id] else {
            return OSStatus(eventNotHandledErr)
        }
        guard pressed else {
            pressedIDs.remove(id)
            return noErr
        }
        guard pressedIDs.insert(id).inserted, desktopActive else { return noErr }
        let live = LiveSession.shared
        if let recording, recordingWindow?.isKeyWindow == true {
            cancelRecording()
            if action != recording { shortcutError = "Already used for \(action.title)." }
            return noErr
        }
        switch action {
        case .start:
            guard enabled else { return noErr }
            if live.phase == .idle { ScubadiveHome.shared.startLive() }
            else { live.stop() }
        case .handoff:
            if enabled { LiveHandoff.shared.toggle() }
        case .mute:
            if live.phase == .talking { live.toggleMute() }
        case .stop:
            if live.phase != .idle { live.stop() }
        }
        return noErr
    }
}

@MainActor struct LiveShortcutSettings: View {
    @ObservedObject private var shortcuts = LiveShortcuts.shared
    @AppStorage("live.notch.haptics") private var notchHaptics = true
    @AppStorage(LivePlacement.key) private var placement = LivePlacement.notch

    var body: some View {
        Section("Live controls") {
            Picker("Placement", selection: $placement) {
                Text("Automatic").tag(LivePlacement.notch)
                Text("Menu bar only").tag(LivePlacement.menuBar)
                Text("Bubble only").tag(LivePlacement.bubble)
                Text("App only").tag(LivePlacement.appOnly)
            }
            .pickerStyle(.segmented)
            .onChange(of: placement) { _, value in LiveHUD.shared.changePlacement(value) }
            switch placement {
            case .notch:
                Text("Live follows you between displays. Hover over the notch for controls. On other displays, use the bubble or menu bar.")
                    .foregroundStyle(.secondary)
                Toggle("Trackpad feedback when the notch opens", isOn: $notchHaptics)
            case .menuBar:
                Text("Open the dive mask in the menu bar. Approval requests still appear on screen.")
                    .foregroundStyle(.secondary)
            case .appOnly:
                Text("Open Scubadive from the Dock or use a shortcut. Live controls appear only during calls.")
                    .foregroundStyle(.secondary)
            case .bubble:
                Text("Click the floating bubble to open the menu. During a call, the controls follow you between displays.")
                    .foregroundStyle(.secondary)
            }
        }
        Section("Keyboard shortcuts") {
            Toggle("Enable global shortcuts for Live and handoff", isOn: $shortcuts.enabled)
            Text("Starting Live can turn on your microphone, use your sharing settings and incur OpenAI API charges.")
                .font(.callout).foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
            ForEach(LiveShortcut.allCases, id: \.self) { action in
                LabeledContent(action.title) {
                    HStack(spacing: 8) {
                        if shortcuts.unavailable.contains(action) {
                            Label("Unavailable", systemImage: "exclamationmark.triangle")
                                .foregroundStyle(.orange)
                        }
                        Button {
                            shortcuts.record(action)
                        } label: {
                            Text(shortcuts.recording == action ? "Press keys…" : shortcuts.bindings[action].label)
                                .font(.system(size: 13, weight: .medium, design: .rounded))
                                .frame(minWidth: 105, minHeight: 21)
                        }
                        .buttonStyle(.bordered)
                        .tint(shortcuts.recording == action ? .mint : nil)
                        .accessibilityLabel("Change shortcut for \(action.title)")
                        .accessibilityValue(shortcuts.recording == action ? "Recording" : shortcuts.bindings[action].label)
                    }
                }
            }
            if !shortcuts.shortcutError.isEmpty {
                Text(shortcuts.shortcutError).font(.callout).fixedSize(horizontal: false, vertical: true)
            }
            Text("Click a shortcut, then press a key with Control, Option or Command. Escape cancels. Shortcuts can override keys used in other apps.")
                .font(.callout).foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
            HStack {
                Text("Mute and End Live work globally during a call, even when the start shortcut is off.")
                    .font(.callout).foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
                Spacer()
                Button("Restore defaults") { shortcuts.reset() }
            }
            .onDisappear { shortcuts.cancelRecording() }
            .onReceive(NotificationCenter.default.publisher(for: NSWindow.didResignKeyNotification)) { _ in
                shortcuts.cancelRecording()
            }
            if !shortcuts.unavailable.isEmpty {
                Text("macOS or another app may be using an unavailable shortcut. Check Keyboard Shortcuts in System Settings. Call controls retry when Live starts.")
                    .font(.callout).fixedSize(horizontal: false, vertical: true)
                Button("Retry shortcuts") { shortcuts.update() }
            }
        }
    }
}
