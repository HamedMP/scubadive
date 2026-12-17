// Build with mac/build.sh alongside the Rust host.
// The parent owns stdin. Losing that pipe ends the granted voice session.
import AppKit
import ApplicationServices
import Darwin

private func log(_ text: String) {
    FileHandle.standardError.write(Data(("Scubadive: " + text + "\n").utf8))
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

private let skydiveID = "com.openai.sky.dive"

private struct Route {
    let virtual: String
    let previous: AudioDevices.Snapshot
    let app: NSRunningApplication
}

// A missing launcher is not the same as a terminated process. A process
// that's launching, live, ambiguous or inaccessible blocks input recovery.
private func microphoneIsSafe(expected: NSRunningApplication? = nil) -> Bool {
    let apps = NSRunningApplication.runningApplications(withBundleIdentifier: skydiveID)
    if apps.isEmpty { return expected == nil || expected?.isTerminated == true }
    guard apps.count == 1, let app = apps.first, app.isFinishedLaunching,
          expected == nil || app.processIdentifier == expected?.processIdentifier,
          AXIsProcessTrusted() else { return false }
    return control(app)?.0 == .idle
}

private func resetAudio() -> Bool {
    AXUIElementSetMessagingTimeout(AXUIElementCreateSystemWide(), 0.15)
    return AudioDevices.restore(AudioDevices.snapshot()) {
        for sample in 0..<4 {
            if sample > 0 { Thread.sleep(forTimeInterval: 0.1) }
            guard microphoneIsSafe() else { return false }
        }
        return true
    }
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
        let bundleID = skydiveID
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
        guard let virtual = AudioDevices.configuredUID, let previous = AudioDevices.currentInput,
              active else {
            log("Check the selected virtual microphone and Mac input.")
            return false
        }
        route = Route(virtual: virtual, previous: AudioDevices.snapshot(), app: app)
        guard active, AudioDevices.activate(virtual, replacing: previous),
              let (state, button) = control(app), state == .idle,
              active, AudioDevices.currentInput == virtual,
              AXUIElementPerformAction(button, kAXPressAction as CFString) == .success else {
            return false
        }
        let deadline = ProcessInfo.processInfo.systemUptime + 2.5
        while active && ProcessInfo.processInfo.systemUptime < deadline {
            Thread.sleep(forTimeInterval: 0.075)
            guard AudioDevices.currentInput == virtual else { return false }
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
            let launcher = control(route.app)
            if launcher?.0 == .idle || (route.app.isTerminated && microphoneIsSafe(expected: route.app)) {
                idleCount += 1
                if idleCount >= 4 {
                    let restored = AudioDevices.restore(route.previous, automaticInput: route.virtual) {
                        microphoneIsSafe(expected: route.app)
                    }
                    guard restored else { break }
                    self.route = nil
                    return true
                }
            } else {
                idleCount = 0
                if let (state, button) = launcher, pressed != state {
                    pressed = state
                    _ = AXUIElementPerformAction(button, kAXPressAction as CFString)
                }
            }
            Thread.sleep(forTimeInterval: 0.1)
        }
        log("Could not verify mute and audio restoration. Check Skydive and your Mac audio devices.")
        return false
    }

    // Only the two fixed actions on this one app are reachable from the
    // approved Skydive menu session. Never force-quit or accept arguments.
    private func requestApp(open: Bool) -> Bool {
        guard active, !guardOnly, route == nil else { return false }
        let identifier = skydiveID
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
                else if active && route != nil && stop() {
                    // A rejected startup can already have switched inputs.
                    // Retry only after verifying mute and restoring the route.
                    response = "unavailable"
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

private func checkSetup(requireLauncher: Bool = true) -> Bool {
    let driver = AudioDevices.configuredUID != nil
    let accessible = AXIsProcessTrusted()
    let app = NSRunningApplication.runningApplications(withBundleIdentifier: "com.openai.sky.dive").first
    let idle = accessible && app.map { control($0)?.0 == .idle } == true
    print("Virtual mic    \(driver ? "ready" : "missing")")
    print("Accessibility  \(accessible ? "ready" : "allow access in System Settings > Privacy & Security > Accessibility")")
    print("Skydive        \(app == nil ? "open Skydive" : idle ? "ready" : "open the English launcher and leave it muted")")
    print("Screen view    \(CGPreflightScreenCaptureAccess() ? "available" : "requires Screen Recording permission (optional)")")
    return driver && accessible && (!requireLauncher || idle)
}

@main
private enum Main {
    static func main() {
        let arguments = Array(CommandLine.arguments.dropFirst())
        if arguments == ["--audio-uid"] {
            guard let uid = AudioDevices.configuredUID else { exit(1) }
            print(uid)
            return
        }
        if arguments == ["--test-audio-devices"] {
            guard AudioDevices.selfTest() else { exit(1) }
            print("Synthetic audio device selection passed.")
            return
        }
        if arguments == ["--restore-audio"] {
            guard resetAudio() else {
                print("Couldn’t verify a safe audio reset. Mute or quit Skydive and check Sound settings.")
                exit(1)
            }
            print("Checked the Mac input and output.")
            return
        }
        if arguments == ["--check"] { exit(checkSetup() ? 0 : 1) }
        if arguments == ["--request-access"] || arguments == ["--pairing-access"] {
            let options = ["AXTrustedCheckOptionPrompt": true] as CFDictionary
            _ = AXIsProcessTrustedWithOptions(options)
            exit(checkSetup(requireLauncher: arguments == ["--request-access"]) ? 0 : 1)
        }
        guard arguments.isEmpty || arguments == ["--guard-only"] else { exit(2) }
        let bridge = Bridge(guardOnly: !arguments.isEmpty)
        signal(SIGPIPE, SIG_IGN)
        let interrupts = [SIGTERM, SIGINT, SIGHUP].map { number -> DispatchSourceSignal in
            signal(number, SIG_IGN)
            let source = DispatchSource.makeSignalSource(signal: number, queue: .main)
            source.setEventHandler { bridge.close(locked: false) }
            source.resume()
            return source
        }
        if arguments.isEmpty {
            AXUIElementSetMessagingTimeout(AXUIElementCreateSystemWide(), 0.15)
        }
        let workspaceObservers = [NSWorkspace.willSleepNotification, NSWorkspace.sessionDidResignActiveNotification].map {
            NSWorkspace.shared.notificationCenter.addObserver(forName: $0, object: nil, queue: .main) { _ in
                bridge.close(locked: true)
            }
        }
        let lockObserver = DistributedNotificationCenter.default().addObserver(
            forName: Notification.Name("com.apple.screenIsLocked"), object: nil, queue: .main
        ) { _ in bridge.close(locked: true) }

        DispatchQueue.global().async {
            while let command = readLine() { bridge.submit(command) }
            bridge.close(locked: false)
        }
        withExtendedLifetime((interrupts, workspaceObservers, lockObserver)) {
            RunLoop.main.run()
        }
    }
}
