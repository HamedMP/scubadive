// Build with swiftc mac/Bridge.swift -o target/release/ScubadiveBridge.
// The parent owns stdin. Losing that pipe ends the granted voice session.
import AppKit
import ApplicationServices
import CoreAudio
import Darwin

private func log(_ text: String) {
    FileHandle.standardError.write(Data(("Scubadive: " + text + "\n").utf8))
}

private enum Input {
    private static let system = AudioObjectID(kAudioObjectSystemObject)

    private static func address(_ selector: AudioObjectPropertySelector) -> AudioObjectPropertyAddress {
        AudioObjectPropertyAddress(mSelector: selector, mScope: kAudioObjectPropertyScopeGlobal,
                                   mElement: kAudioObjectPropertyElementMain)
    }

    static var current: AudioDeviceID? {
        var property = address(kAudioHardwarePropertyDefaultInputDevice)
        var id = AudioDeviceID(0)
        var size = UInt32(MemoryLayout.size(ofValue: id))
        guard AudioObjectGetPropertyData(system, &property, 0, nil, &size, &id) == noErr,
              id != kAudioObjectUnknown else { return nil }
        return id
    }

    static func uid(_ id: AudioDeviceID) -> String? {
        var property = address(kAudioDevicePropertyDeviceUID)
        var value: Unmanaged<CFString>?
        var size = UInt32(MemoryLayout.size(ofValue: value))
        guard AudioObjectGetPropertyData(id, &property, 0, nil, &size, &value) == noErr,
              let value else { return nil }
        return value.takeRetainedValue() as String
    }

    static func blackHole() -> AudioDeviceID? {
        var property = address(kAudioHardwarePropertyDevices)
        var size: UInt32 = 0
        guard AudioObjectGetPropertyDataSize(system, &property, 0, nil, &size) == noErr,
              size > 0 else { return nil }
        var ids = [AudioDeviceID](repeating: 0, count: Int(size) / MemoryLayout<AudioDeviceID>.stride)
        let result = ids.withUnsafeMutableBytes {
            AudioObjectGetPropertyData(system, &property, 0, nil, &size, $0.baseAddress!)
        }
        guard result == noErr else { return nil }
        return ids.first { uid($0) == "BlackHole2ch_UID" }
    }

    static func select(_ id: AudioDeviceID) -> Bool {
        if current == id { return true }
        var property = address(kAudioHardwarePropertyDefaultInputDevice)
        var value = id
        let size = UInt32(MemoryLayout.size(ofValue: id))
        guard AudioObjectSetPropertyData(system, &property, 0, nil, size, &value) == noErr else {
            return false
        }
        for _ in 0..<12 {
            Thread.sleep(forTimeInterval: 0.025)
            if current == id { return true }
        }
        return false
    }
}

private enum State { case idle, connecting, live }

private func readAX(_ element: AXUIElement, _ key: String) -> CFTypeRef? {
    var value: CFTypeRef?
    guard AXUIElementCopyAttributeValue(element, key as CFString, &value) == .success else { return nil }
    return value
}

// Scope all actions to a single launcher in the original app process.
// An unfamiliar label or ambiguous result is an error, never a keyboard fallback.
private func control(_ app: NSRunningApplication) -> (State, AXUIElement)? {
    guard !app.isTerminated else { return nil }
    let root = AXUIElementCreateApplication(app.processIdentifier)
    guard let windows = readAX(root, kAXWindowsAttribute) as? [AXUIElement] else { return nil }
    var nodes = windows.filter { readAX($0, kAXTitleAttribute) as? String == "Skydive Launcher" }
    guard nodes.count == 1 else { return nil }
    var match: (State, AXUIElement)?
    let deadline = ProcessInfo.processInfo.systemUptime + 0.25
    for _ in 0..<256 {
        guard let node = nodes.popLast() else { return match }
        guard ProcessInfo.processInfo.systemUptime < deadline else { return nil }
        if readAX(node, kAXRoleAttribute) as? String == kAXButtonRole {
            var state: State?
            for key in [kAXDescriptionAttribute, kAXTitleAttribute, kAXHelpAttribute] {
                let found: State
                switch readAX(node, key) as? String {
                case "Speak to Skydive", "Unmute microphone": found = .idle
                case "Cancel voice connection": found = .connecting
                case "Mute microphone": found = .live
                default: continue
                }
                if let state, state != found { return nil }
                state = found
            }
            if let state {
                guard match == nil else { return nil }
                match = (state, node)
            }
        }
        if let children = readAX(node, kAXChildrenAttribute) as? [AXUIElement] {
            nodes.append(contentsOf: children)
        }
    }
    return nil
}

private struct Route {
    let previous: AudioDeviceID
    let previousUID: String
    let virtual: AudioDeviceID
    let app: NSRunningApplication
}

// Device and AX work is serialized. The main run loop can still notify the
// parent immediately when a lock interrupts a pending startup.
private final class Bridge: @unchecked Sendable {
    private let guardOnly: Bool
    private let worker = DispatchQueue(label: "scubadive.bridge")
    private var alreadyListening = false
    private var route: Route? // worker only
    private let gate = NSLock()
    private var closing = false // protected by gate

    init(guardOnly: Bool) { self.guardOnly = guardOnly }

    private var active: Bool {
        gate.lock()
        defer { gate.unlock() }
        return !closing
    }

    private func start() -> Bool {
        alreadyListening = false
        if guardOnly { return true }
        guard route == nil, AXIsProcessTrusted(), active else { return false }
        // The launcher can disappear while paired. Reopen it only when the
        // approved phone explicitly asks to speak, never on a ping or scan.
        let bundleID = "com.openai.sky.dive"
        func running() -> NSRunningApplication? {
            NSRunningApplication.runningApplications(withBundleIdentifier: bundleID).first
        }
        if running().flatMap(control) == nil {
            let launch = Process()
            launch.executableURL = URL(fileURLWithPath: "/usr/bin/open")
            launch.arguments = ["-b", bundleID]
            launch.standardInput = FileHandle.nullDevice
            launch.standardOutput = FileHandle.nullDevice
            try? launch.run()
            let deadline = ProcessInfo.processInfo.systemUptime + 1.8
            while active && ProcessInfo.processInfo.systemUptime < deadline {
                if running().flatMap(control) != nil { break }
                Thread.sleep(forTimeInterval: 0.1)
            }
        }
        guard let app = running(), let (initial, _) = control(app) else { return false }
        // Never take over an existing voice session or touch its audio route.
        guard initial == .idle else {
            alreadyListening = true
            return false
        }
        guard let virtual = Input.blackHole(), let previous = Input.current,
              let previousUID = Input.uid(previous), active else {
            log("Grant Accessibility, install BlackHole 2ch and open the muted English Skydive launcher.")
            return false
        }
        route = Route(previous: previous, previousUID: previousUID, virtual: virtual, app: app)
        guard Input.select(virtual), let (state, button) = control(app), state == .idle,
              active, Input.current == virtual,
              AXUIElementPerformAction(button, kAXPressAction as CFString) == .success else {
            return false
        }
        let deadline = ProcessInfo.processInfo.systemUptime + 2.5
        while active && ProcessInfo.processInfo.systemUptime < deadline {
            Thread.sleep(forTimeInterval: 0.075)
            guard Input.current == virtual else { return false }
            if control(app)?.0 == .live { return true }
        }
        return false
    }

    private func stop() -> Bool {
        guard let route else { return true }
        let deadline = ProcessInfo.processInfo.systemUptime + 2.5
        var pressed: State?
        var idleCount = 0
        while ProcessInfo.processInfo.systemUptime < deadline {
            if let (state, button) = control(route.app) {
                if state == .idle {
                    idleCount += 1
                    if idleCount >= 4 {
                        guard let current = Input.current else { break }
                        // A person may have chosen another device during this turn.
                        if current == route.virtual && current != route.previous {
                            guard Input.uid(route.previous) == route.previousUID,
                                  Input.select(route.previous) else { break }
                        }
                        self.route = nil
                        return true
                    }
                } else {
                    idleCount = 0
                    if pressed != state {
                        pressed = state
                        _ = AXUIElementPerformAction(button, kAXPressAction as CFString)
                    }
                }
            } else {
                idleCount = 0
            }
            Thread.sleep(forTimeInterval: 0.1)
        }
        log("Could not verify mute and input restoration. Check Skydive and the Mac input manually.")
        return false
    }

    // Only the two fixed actions on this one app are reachable from the
    // approved Skydive menu session. Never force-quit or accept arguments.
    private func requestApp(open: Bool) -> Bool {
        guard active, !guardOnly, route == nil else { return false }
        let identifier = "com.openai.sky.dive"
        if open {
            let launch = Process()
            launch.executableURL = URL(fileURLWithPath: "/usr/bin/open")
            launch.arguments = ["-b", identifier]
            launch.standardInput = FileHandle.nullDevice
            launch.standardOutput = FileHandle.nullDevice
            do { try launch.run() } catch { return false }
            launch.waitUntilExit()
            return launch.terminationStatus == 0
        }
        let apps = NSRunningApplication.runningApplications(withBundleIdentifier: identifier)
        if apps.isEmpty { return true }
        guard apps.count == 1, let app = apps.first else { return false }
        return app.terminate()
    }

    func submit(_ command: String) {
        worker.async { [self] in
            guard active else { return }
            let response: String
            switch command {
            case "start":
                if start() { response = "ready" }
                else if route == nil && active && !guardOnly {
                    // The Mac input was never switched. Pairing is still safe.
                    response = alreadyListening ? "busy" : "unavailable"
                }
                else {
                    log("Voice startup failed.")
                    response = "error"
                }
            case "open-skydive", "quit-skydive":
                response = requestApp(open: command == "open-skydive") ? "requested" : "declined"
            case "stop": response = stop() ? "muted" : "error"
            default: response = "error"
            }
            gate.lock()
            if !closing { print(response); fflush(stdout) }
            gate.unlock()
            if response == "error" && command == "start" { _ = stop() }
        }
    }

    func close(locked: Bool) {
        gate.lock()
        defer { gate.unlock() }
        guard !closing else { return }
        closing = true
        if locked { print("locked"); fflush(stdout) }
        worker.async { [self] in exit(stop() ? 0 : 1) }
    }
}

let arguments = Array(CommandLine.arguments.dropFirst())
private func checkSetup(requireLauncher: Bool = true) -> Bool {
    let driver = Input.blackHole() != nil
    let accessible = AXIsProcessTrusted()
    let app = NSRunningApplication.runningApplications(withBundleIdentifier: "com.openai.sky.dive").first
    let idle = accessible && app.map { control($0)?.0 == .idle } == true
    print("BlackHole 2ch  \(driver ? "ready" : "missing")")
    print("Accessibility  \(accessible ? "ready" : "allow access in System Settings > Privacy & Security > Accessibility")")
    print("Skydive        \(app == nil ? "open Skydive" : idle ? "ready" : "open the English launcher and leave it muted")")
    print("Screen view    \(CGPreflightScreenCaptureAccess() ? "available" : "requires Screen Recording permission (optional)")")
    return driver && accessible && (!requireLauncher || idle)
}

if arguments == ["--check"] { exit(checkSetup() ? 0 : 1) }
if arguments == ["--request-access"] || arguments == ["--pairing-access"] {
    let options = ["AXTrustedCheckOptionPrompt": true] as CFDictionary
    _ = AXIsProcessTrustedWithOptions(options)
    exit(checkSetup(requireLauncher: arguments == ["--request-access"]) ? 0 : 1)
}
guard arguments.isEmpty || arguments == ["--guard-only"] else { exit(2) }
private let bridge = Bridge(guardOnly: !arguments.isEmpty)
signal(SIGPIPE, SIG_IGN)
private let interrupts = [SIGTERM, SIGINT, SIGHUP].map { number -> DispatchSourceSignal in
    signal(number, SIG_IGN)
    let source = DispatchSource.makeSignalSource(signal: number, queue: .main)
    source.setEventHandler { bridge.close(locked: false) }
    source.resume()
    return source
}
if arguments.isEmpty {
    AXUIElementSetMessagingTimeout(AXUIElementCreateSystemWide(), 0.15)
}
private let workspaceObservers = [NSWorkspace.willSleepNotification, NSWorkspace.sessionDidResignActiveNotification].map {
    NSWorkspace.shared.notificationCenter.addObserver(forName: $0, object: nil, queue: .main) { _ in
        bridge.close(locked: true)
    }
}
private let lockObserver = DistributedNotificationCenter.default().addObserver(
    forName: Notification.Name("com.apple.screenIsLocked"), object: nil, queue: .main
) { _ in bridge.close(locked: true) }

DispatchQueue.global().async {
    while let command = readLine() { bridge.submit(command) }
    bridge.close(locked: false)
}
RunLoop.main.run()
