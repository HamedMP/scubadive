import AppKit
import Carbon.HIToolbox
import SwiftUI
import Combine

private enum LiveShortcut: String, CaseIterable {
    case start = "Start or stop Live"
    case handoff = "Hand off at cursor"
    case mute = "Mute or unmute"
    case stop = "End Live"

    var keyCode: UInt32 {
        switch self {
        case .start: return UInt32(kVK_Space)
        case .handoff: return UInt32(kVK_ANSI_S)
        case .mute: return UInt32(kVK_ANSI_M)
        case .stop: return UInt32(kVK_Escape)
        }
    }

    func modifiers(alternateStart: Bool, alternateHandoff: Bool) -> UInt32 {
        if self == .handoff && !alternateHandoff { return UInt32(optionKey) }
        return UInt32(controlKey) | (self == .start && !alternateStart ? 0 : UInt32(optionKey))
    }

    func displayName(alternateStart: Bool, alternateHandoff: Bool) -> String {
        switch self {
        case .start: return alternateStart ? "Control + Option + Space" : "Control + Space"
        case .handoff: return alternateHandoff ? "Control + Option + S" : "Option + S"
        case .mute: return "Control + Option + M"
        case .stop: return "Control + Option + Escape"
        }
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
    private static let alternateKey = "live.shortcuts.alternateStart"

    @Published var enabled = UserDefaults.standard.bool(forKey: LiveShortcuts.enabledKey) {
        didSet {
            UserDefaults.standard.set(enabled, forKey: Self.enabledKey)
            update()
        }
    }
    @Published var alternateStart = UserDefaults.standard.bool(forKey: LiveShortcuts.alternateKey) {
        didSet {
            UserDefaults.standard.set(alternateStart, forKey: Self.alternateKey)
            update()
        }
    }
    private static let handoffKey = "live.shortcuts.controlOptionS"
    @Published var alternateHandoff = UserDefaults.standard.bool(forKey: LiveShortcuts.handoffKey) {
        didSet {
            UserDefaults.standard.set(alternateHandoff, forKey: Self.handoffKey)
            update()
        }
    }

    @Published fileprivate private(set) var unavailable = Set<LiveShortcut>()
    private var phaseObserver: AnyCancellable?
    private var suspended = true
    private var handler: EventHandlerRef?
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
            let modifiers = shortcut.modifiers(alternateStart: alternateStart, alternateHandoff: alternateHandoff)
            var ref: EventHotKeyRef?
            if RegisterEventHotKey(shortcut.keyCode, modifiers, key, target, 0, &ref) == noErr, let ref {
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
                LabeledContent(action.rawValue) {
                    HStack(spacing: 8) {
                        if shortcuts.unavailable.contains(action) {
                            Label("Unavailable", systemImage: "exclamationmark.triangle")
                                .foregroundStyle(.orange)
                        }
                        if action == .handoff {
                            Picker("Hand off at cursor", selection: $shortcuts.alternateHandoff) {
                                Text("Option + S").tag(false)
                                Text("Control + Option + S").tag(true)
                            }.labelsHidden().fixedSize()
                        } else {
                            Text(action.displayName(alternateStart: shortcuts.alternateStart, alternateHandoff: shortcuts.alternateHandoff))
                        }
                    }
                }
                .opacity((action == .start || action == .handoff) && !shortcuts.enabled ? 0.65 : 1)
            }
            Text("Mute and End Live work globally during a call, even when the start shortcut is off.")
                .font(.callout).foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
            if shortcuts.enabled {
                Text("Open the composer beside your cursor. Review any selection before sending. Choose Control + Option + S to keep Option + S available for typing symbols.")
                    .font(.callout).foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
                Toggle("Use Control + Option + Space to start or stop", isOn: $shortcuts.alternateStart)
                Text("Control + Space may switch keyboard input sources on your Mac. Choose the alternative above to keep that shortcut.")
                    .font(.callout).foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
            }
            if !shortcuts.unavailable.isEmpty {
                Text("macOS or another app may be using an unavailable shortcut. Check Keyboard Shortcuts in System Settings. Call controls retry when Live starts.")
                    .font(.callout).fixedSize(horizontal: false, vertical: true)
                Button("Retry shortcuts") { shortcuts.update() }
            }
        }
    }
}
