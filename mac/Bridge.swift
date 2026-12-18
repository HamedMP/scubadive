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
    var requestedVoice = false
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

private func showLauncher() -> Bool {
    let launch = Process()
    launch.executableURL = URL(fileURLWithPath: "/usr/bin/open")
    launch.arguments = ["-b", skydiveID]
    launch.standardInput = FileHandle.nullDevice
    launch.standardOutput = FileHandle.nullDevice
    do { try launch.run() } catch { return false }
    launch.waitUntilExit()
    return launch.terminationStatus == 0
}

// Only an explicit switch or reset may bring an existing launcher forward.
// A hidden launcher never counts as proof that the microphone is muted.
private func safeForInputSwitch() -> Bool {
    let apps = NSRunningApplication.runningApplications(withBundleIdentifier: skydiveID)
    if apps.count == 1, let app = apps.first {
        guard AXIsProcessTrusted() else { return false }
        if control(app) == nil && !app.isTerminated {
            guard showLauncher() else { return false }
            return stableMute(attempts: 23)
        }
    }
    return stableMute()
}

private func stableMute(attempts: Int = 10) -> Bool {
    var count = 0
    for _ in 0..<attempts {
        count = microphoneIsSafe() ? count + 1 : 0
        if count == 4 { return true }
        Thread.sleep(forTimeInterval: 0.1)
    }
    return false
}

private func resetAudio() -> Bool {
    AXUIElementSetMessagingTimeout(AXUIElementCreateSystemWide(), 0.15)
    return AudioDevices.restore(AudioDevices.snapshot(), canExposeMicrophone: safeForInputSwitch)
}

// Device and AX work is serialized. The main run loop can still notify the
// parent immediately when a lock interrupts a pending startup.
private final class Bridge: @unchecked Sendable {
    private let guardOnly: Bool
    private let phoneControl: Bool
    private let worker = DispatchQueue(label: "scubadive.bridge")
    private enum Failure: String { case busy, unavailable, access, input, connection }
    private var failure = Failure.unavailable
    private var route: Route? // worker only
    private let gate = NSLock()
    private var closing = false // protected by gate

    init(guardOnly: Bool, phoneControl: Bool) {
        self.guardOnly = guardOnly
        self.phoneControl = phoneControl
    }

    private var active: Bool {
        gate.lock()
        defer { gate.unlock() }
        return !closing
    }

    // SwiftUI can briefly publish an empty hosting view while the launcher
    // expands or Core Audio changes devices. Retry reads, never a press.
    private func waitForControl(_ app: NSRunningApplication, until deadline: TimeInterval) -> (State, AXUIElement)? {
        while active && !app.isTerminated && ProcessInfo.processInfo.systemUptime < deadline {
            if let result = control(app) { return result }
            Thread.sleep(forTimeInterval: 0.065)
        }
        return nil
    }

    private func start() -> Bool {
        failure = .unavailable
        if guardOnly { return true }
        guard route == nil, active else { return false }
        guard AXIsProcessTrusted() else { failure = .access; return false }
        func running() -> NSRunningApplication? {
            let apps = NSRunningApplication.runningApplications(withBundleIdentifier: skydiveID)
            return apps.count == 1 ? apps.first : nil
        }
        let began = ProcessInfo.processInfo.systemUptime
        var app = running()
        var initial = app.flatMap { waitForControl($0, until: began + 0.22) }
        if initial == nil {
            // Reopen only on an explicit voice request, never from a ping.
            _ = requestApp(open: true)
            while active && ProcessInfo.processInfo.systemUptime < began + 2.2 {
                app = running()
                if let app {
                    initial = waitForControl(app, until: began + 2.2)
                    if initial != nil { break }
                }
                Thread.sleep(forTimeInterval: 0.075)
            }
        }
        guard let app, let initial else { return false }
        // Only a paired menu session with Skydive control may take over.
        // Keep a live virtual route intact. For a different input, confirm
        // mute before switching devices and starting a fresh voice turn.
        if initial.0 != .idle && !phoneControl { failure = .busy; return false }
        failure = .input
        guard let virtual = AudioDevices.configuredUID, let previous = AudioDevices.currentInput,
              active else { return false }
        if initial.0 != .idle {
            if initial.0 == .live && previous == virtual {
                let snapshot = AudioDevices.snapshot()
                guard active, control(app)?.0 == .live, AudioDevices.currentInput == virtual else { return false }
                route = Route(virtual: virtual, previous: snapshot, app: app, requestedVoice: true)
                return true
            }
            guard confirmMute(app, canPress: true, until: began + 3.5) else { failure = .busy; return false }
        }
        route = Route(virtual: virtual, previous: AudioDevices.snapshot(), app: app)
        guard active, AudioDevices.activate(virtual, replacing: previous) else { return false }
        let now = ProcessInfo.processInfo.systemUptime
        failure = .unavailable
        guard let (state, button) = waitForControl(app, until: now + 0.8), state == .idle else { return false }
        failure = .input
        guard active, AudioDevices.currentInput == virtual else { return false }
        failure = .connection
        // A timed-out press may still have reached the launcher. Only a
        // turn that attempted a press can own a subsequent mute or cancel.
        route?.requestedVoice = true
        guard AXUIElementPerformAction(button, kAXPressAction as CFString) == .success else { return false }
        let deadline = min(began + 6.0, ProcessInfo.processInfo.systemUptime + 4.5)
        while active && ProcessInfo.processInfo.systemUptime < deadline {
            Thread.sleep(forTimeInterval: 0.075)
            guard AudioDevices.currentInput == virtual else { failure = .input; return false }
            if control(app)?.0 == .live { return true }
        }
        return false
    }

    // Press each recognized action at most once. Repeating a blind toggle
    // (including Command-D) could unmute or affect the foreground app.
    private func confirmMute(_ app: NSRunningApplication, canPress: Bool, until deadline: TimeInterval) -> Bool {
        var pressedMute = false, pressedCancel = false, revealed = false
        var idleCount = 0
        while ProcessInfo.processInfo.systemUptime < deadline {
            if app.isTerminated { return microphoneIsSafe(expected: app) }
            if let (state, button) = control(app) {
                if state == .idle {
                    idleCount += 1
                    if idleCount >= 4 { return true }
                } else {
                    idleCount = 0
                    let pressed = state == .live ? pressedMute : pressedCancel
                    if canPress && !pressed {
                        if state == .live { pressedMute = true } else { pressedCancel = true }
                        _ = AXUIElementPerformAction(button, kAXPressAction as CFString)
                    }
                }
            } else {
                idleCount = 0
                if active && !revealed && !app.isTerminated {
                    revealed = true
                    _ = showLauncher()
                }
            }
            Thread.sleep(forTimeInterval: 0.1)
        }
        return false
    }

    private func muteSkydive() -> Bool {
        guard phoneControl, active, route == nil, AXIsProcessTrusted() else { return false }
        let apps = NSRunningApplication.runningApplications(withBundleIdentifier: skydiveID)
        if apps.isEmpty { return true }
        guard apps.count == 1, let app = apps.first else { return false }
        return confirmMute(app, canPress: true, until: ProcessInfo.processInfo.systemUptime + 3.5)
    }

    private func stop() -> Bool {
        guard let route else { return true }
        guard confirmMute(route.app, canPress: route.requestedVoice, until: ProcessInfo.processInfo.systemUptime + 2.5),
              AudioDevices.restore(route.previous, automaticInput: route.virtual, canExposeMicrophone: {
                  microphoneIsSafe(expected: route.app)
              }) else {
            log("Could not verify mute and audio restoration.")
            return false
        }
        self.route = nil
        return true
    }

    // Only fixed commands on this one app are reachable from the
    // approved Skydive menu session. Never force-quit or accept arguments.
    private func requestApp(open: Bool) -> Bool {
        guard active, !guardOnly, route == nil else { return false }
        let identifier = skydiveID
        if open {
            return showLauncher()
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
                    response = failure.rawValue
                }
                else if active && route != nil && stop() {
                    // A rejected startup can already have switched inputs.
                    // Retry only after verifying mute and restoring the route.
                    response = failure.rawValue
                }
                else {
                    log("Voice startup failed.")
                    response = "error"
                }
            case let local where local.hasPrefix("local-input "):
                let data = Data(base64Encoded: String(local.dropFirst("local-input ".count)))
                if route == nil, let data, let uid = String(data: data, encoding: .utf8),
                   AudioDevices.changeInput(to: uid, ifSafe: { active && safeForInputSwitch() && active }) {
                    response = "requested"
                } else { response = "declined" }
            case "input-mac", "input-phone":
                let uid = command == "input-mac" ? AudioDevices.builtInUID : AudioDevices.configuredUID
                if !guardOnly, route == nil, let uid,
                   AudioDevices.changeInput(to: uid, ifSafe: { active && safeForInputSwitch() && active }) {
                    response = "requested"
                } else { response = "declined" }
            case "mute-skydive": response = muteSkydive() ? "requested" : "declined"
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
    let idle = accessible && app != nil && stableMute()
    print("Virtual mic    \(driver ? "ready" : "missing")")
    print("App control    \(accessible ? "ready" : ControlPermission.guidance)")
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
        if arguments.count == 2, arguments[0] == "--set-input" {
            AXUIElementSetMessagingTimeout(AXUIElementCreateSystemWide(), 0.15)
            exit(AudioDevices.changeInput(to: arguments[1], ifSafe: safeForInputSwitch) ? 0 : 1)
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
        guard arguments.isEmpty || arguments == ["--guard-only"] || arguments == ["--phone-control"] else { exit(2) }
        let bridge = Bridge(guardOnly: arguments == ["--guard-only"], phoneControl: arguments == ["--phone-control"])
        signal(SIGPIPE, SIG_IGN)
        let interrupts = [SIGTERM, SIGINT, SIGHUP].map { number -> DispatchSourceSignal in
            signal(number, SIG_IGN)
            let source = DispatchSource.makeSignalSource(signal: number, queue: .main)
            source.setEventHandler { bridge.close(locked: false) }
            source.resume()
            return source
        }
        AXUIElementSetMessagingTimeout(AXUIElementCreateSystemWide(), 0.15)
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
