import AppKit
import AVFoundation
import CoreImage.CIFilterBuiltins

@MainActor final class Session: ObservableObject {
    static let shared = Session()
    enum Phase { case idle, checking, waiting, scan, approve, confirming, paired, stopping }
    @Published private(set) var phase: Phase = .idle
    @Published private(set) var qr: NSImage?
    @Published private(set) var message = ""
    @Published var code = ""
    @Published private(set) var invitation = ""
    @Published private(set) var copied = false
    @Published private(set) var recordingDuration: TimeInterval = 0
    private var recording: AVAudioPlayer?
    private var expiry: Task<Void, Never>?

    func deleteRecording() {
        expiry?.cancel()
        recording?.stop()
        recording = nil
        recordingDuration = 0
    }

    func playRecording() {
        guard let recording else { return }
        guard AudioDevices.canPlayRecording else {
            audioNotice = "Select speakers or headphones as your Mac output to hear the recording."
            return
        }
        recording.currentTime = 0
        audioNotice = recording.play() ? "" : "Couldn’t play the recording. Check your Mac output."
    }

    // Only the helper's private stdout carries clips. Never write a recording to disk.
    private nonisolated static func readClip(_ handle: FileHandle) throws -> Data? {
        func read(_ count: Int) throws -> Data? {
            var data = Data()
            while data.count < count {
                guard let part = try handle.read(upToCount: count - data.count), !part.isEmpty else { return nil }
                data.append(part)
            }
            return data
        }
        guard let header = try read(4) else { return nil }
        let size = header.reduce(0) { ($0 << 8) | Int($1) }
        guard (3840...63*3840).contains(size), size % 3840 == 0 else { return nil }
        return try read(size)
    }

    private func receiveClip(_ pcm: Data, from child: Process) {
        guard process === child, phase == .paired else { return }
        deleteRecording()
        // Mono 24 kHz signed 16-bit little-endian PCM, exactly as received.
        var wav = Data("RIFF".utf8)
        func append<T: FixedWidthInteger>(_ x: T) {
            var value = x.littleEndian
            withUnsafeBytes(of: &value) { wav.append(contentsOf: $0) }
        }
        append(UInt32(36 + pcm.count))
        wav.append(contentsOf: "WAVEfmt ".utf8)
        append(UInt32(16))
        append(UInt16(1))
        append(UInt16(1))
        append(UInt32(24000))
        append(UInt32(48000))
        append(UInt16(2))
        append(UInt16(16))
        wav.append(contentsOf: "data".utf8)
        append(UInt32(pcm.count))
        wav.append(pcm)
        guard let player = try? AVAudioPlayer(data: wav) else {
            audioNotice = "Couldn’t read this recording. Try another voice test."
            return
        }
        recording = player
        recordingDuration = player.duration
        expiry = Task { [weak self] in
            do { try await Task.sleep(for: .seconds(300)) } catch { return }
            self?.deleteRecording()
        }
    }

    private var clipboardChange: Int?

    var manualCode: String {
        guard !tailnet else { return "Copy private link" }
        let value = Array(invitation.uppercased())
        return stride(from: 0, to: value.count, by: 4)
            .map { String(value[$0..<min($0 + 4, value.count)]) }.joined(separator: " ")
    }

    func copyInvitation() {
        guard phase == .scan, !invitation.isEmpty else { return }
        let board = NSPasteboard.general
        board.clearContents()
        copied = board.setString(invitation, forType: .string)
        if copied { clipboardChange = board.changeCount }
    }

    private func clearInvitation() {
        invitation = ""
        copied = false
        if let change = clipboardChange, NSPasteboard.general.changeCount == change {
            NSPasteboard.general.clearContents()
        }
        clipboardChange = nil
    }
    @Published var screen = false
    @Published private(set) var changingScreen = false
    @Published private(set) var screenError = ""
    @Published var skydive = true
    @Published var tailnet = false
    let dryRun = CommandLine.arguments.contains("--self-test")

    private var process: Process?
    private var input: FileHandle?
    private var relay: Relay?
    var configurePhoneLive: ((PhoneLive) -> Void)?
    var liveAuthorization: PhoneLive? { online && phase == .paired && !dryRun ? relay?.live : nil }
    private var activity: NSObjectProtocol?
    private var quitting = false

    @Published var remember = true
    @Published private(set) var trusted = false
    @Published private(set) var online = false
    @Published private(set) var disconnected = false
    @Published private(set) var paused = false
    @Published private(set) var changingAudio = false
    @Published private(set) var audioNotice = ""
    @Published private(set) var storageError = false
    private let store = PhoneKeychain(service: "dev.scubadive.menu.approved")
    private var phone: TrustedPhone?
    var rememberedPairID: String? {
        guard trusted, !storageError, !dryRun, let phone, phone.valid, !phone.tailnet else { return nil }
        return PhoneLive.pairID(phone.key)
    }
    private var retry: Task<Void, Never>?
    private var offlineTimer: Task<Void, Never>?
    private var failures = 0
    private var suspended = false
    private var wakeCheck: Task<Void, Never>?
    private var snapshot = AudioDevices.snapshot()
    private var virtualUID: String?
    var microphone: String {
        virtualUID == AudioDevices.blackHole ? "BlackHole 2ch" : "Scubadive Mic"
    }

    private init() {
        signal(SIGPIPE, SIG_IGN)
        if dryRun { remember = false }
    }

    private var desktopActive: Bool {
        guard !suspended, let state = CGSessionCopyCurrentDictionary() as? [String: Any] else { return false }
        return state[kCGSessionOnConsoleKey] as? Bool == true
            && state["CGSSessionScreenIsLocked"] as? Bool != true
    }

    func resumeDesktop() {
        suspended = false
        wakeCheck?.cancel()
        guard !dryRun, !busy, !quitting else { return }
        // Unlock notifications can precede the WindowServer state change.
        guard desktopActive else {
            wakeCheck = Task { [weak self] in
                for _ in 0..<10 {
                    do { try await Task.sleep(for: .milliseconds(500)) } catch { return }
                    if self?.desktopActive == true { self?.resumeDesktop(); return }
                }
            }
            return
        }
        do {
            if UserDefaults.standard.bool(forKey: "pendingRemoval") {
                forget()
                return
            }
            phone = try store.read()
            storageError = false
            trusted = phone != nil
            disconnected = trusted && UserDefaults.standard.bool(forKey: "phoneDisconnected")
            if trusted && !disconnected { start() } else { message = "" }
        } catch {
            storageError = true
            message = "Can’t read the trusted phone. Unlock your login Keychain and retry."
        }
    }

    func suspendDesktop() {
        suspended = true
        wakeCheck?.cancel()
        retry?.cancel()
        stop()
    }

    private func rememberPhone(_ key: String) {
        guard phase == .confirming, remember, phone == nil else { return }
        let saved = TrustedPhone(key: key, skydive: skydive, tailnet: tailnet)
        guard saved.valid else { return }
        do {
            if !dryRun {
                try store.add(saved)
                UserDefaults.standard.removeObject(forKey: "pausePhoneAudio")
            }
            phone = saved
            trusted = true
            setDisconnected(false)
        } catch {
            message = "Connected for this session only. Couldn’t save the phone in Keychain."
        }
    }

    private func forget() {
        retry?.cancel()
        phone = nil
        trusted = false
        setDisconnected(false)
        paused = false
        if !dryRun {
            do {
                UserDefaults.standard.removeObject(forKey: PhoneLive.handsFreePreference)
                UserDefaults.standard.removeObject(forKey: LiveMemory.phoneKey)
                UserDefaults.standard.removeObject(forKey: LiveGoogle.phoneKey)
                UserDefaults.standard.set(true, forKey: "pendingRemoval")
                try store.remove()
                UserDefaults.standard.removeObject(forKey: "pendingRemoval")
                storageError = false
                UserDefaults.standard.removeObject(forKey: "pausePhoneAudio")
            } catch {
                storageError = true
                message = "Host stopped. Unlock Keychain and retry removing the phone before reopening Scubadive."
            }
        }
    }

    func unpair() {
        stop(unpair: true)
        if trusted || storageError { forget() }
        if !storageError { message = "Phone unpaired." }
    }

    // This preference belongs to the Mac. A phone going offline leaves
    // the host available for its next connection.
    private func setDisconnected(_ value: Bool) {
        disconnected = value
        if !dryRun { UserDefaults.standard.set(value, forKey: "phoneDisconnected") }
    }

    func disconnect() {
        guard trusted, !disconnected else { return }
        setDisconnected(true)
        retry?.cancel()
        stop()
        markOffline()
        clearSharing()
        message = ""
        audioNotice = ""
    }

    func reconnect() {
        guard trusted, !busy, !changingAudio, !storageError, !quitting, desktopActive else { return }
        setDisconnected(false)
        failures = 0
        start()
    }

    private func markOffline() {
        relay?.live.disconnect()
        deleteRecording()
        offlineTimer?.cancel()
        offlineTimer = nil
        online = false
        if let activity { ProcessInfo.processInfo.endActivity(activity) }
        activity = nil
    }

    private func clearSharing() {
        screen = false
        changingScreen = false
        screenError = ""
        relay?.setSharing(false)
    }

    private func heartbeat() {
        if activity == nil {
            activity = ProcessInfo.processInfo.beginActivity(
                options: [.userInitiated, .idleSystemSleepDisabled],
                reason: "Scubadive phone connection")
        }
        online = true
        failures = 0
        offlineTimer?.cancel()
        offlineTimer = Task { [weak self] in
            do { try await Task.sleep(for: .seconds(14)) } catch { return }
            self?.markOffline()
        }
    }

    private func scheduleRetry() {
        guard trusted, !disconnected, !quitting, !suspended else { return }
        retry?.cancel()
        let seconds = 1 << min(failures, 5)
        failures += 1
        retry = Task { [weak self] in
            do { try await Task.sleep(for: .seconds(seconds)) } catch { return }
            guard let self, self.trusted, !self.disconnected, self.desktopActive else { return }
            if self.changingAudio { self.scheduleRetry() } else { self.start() }
        }
    }

    func audioButton() {
        guard !changingAudio, phase == .paired || (!dryRun && phase == .idle) else { return }
        changingAudio = true
        audioNotice = ""
        if phase == .idle {
            if trusted {
                paused = true
                UserDefaults.standard.set(true, forKey: "pausePhoneAudio")
            }
            restoreDevices()
            return
        }
        if !dryRun && trusted && !paused { UserDefaults.standard.set(true, forKey: "pausePhoneAudio") }
        let action = paused ? "audio-resume" : "audio-pause"
        do {
            guard let input else { throw CocoaError(.fileWriteUnknown) }
            try input.write(contentsOf: Data((action + "\n").utf8))
        } catch {
            changingAudio = false
            audioNotice = "Lost contact with the audio helper. Check Sound settings."
            stop()
        }
    }

    func chooseInput(_ uid: String) {
        guard !dryRun, !changingAudio, desktopActive, phase == .idle || phase == .paired else { return }
        changingAudio = true
        audioNotice = ""
        if phase == .idle {
            restoreDevices(inputUID: uid)
            return
        }
        // Serialize a live switch with mic, mute and reconnect requests.
        guard let input else { inputChanged(false); return }
        let encoded = Data(uid.utf8).base64EncodedString()
        do { try input.write(contentsOf: Data(("local-input " + encoded + "\n").utf8)) }
        catch { inputChanged(false) }
    }

    @Published private(set) var accessNeeded = false

    func checkControlAccess() {
        let missing = !AXIsProcessTrusted()
        if accessNeeded != missing { accessNeeded = missing }
    }

    func openControlSettings() {
        _ = AXIsProcessTrustedWithOptions(["AXTrustedCheckOptionPrompt": true] as CFDictionary)
        NSWorkspace.shared.open(URL(string: "x-apple.systempreferences:com.apple.preference.security?Privacy_Accessibility")!)
    }

    private func inputChanged(_ ok: Bool) {
        changingAudio = false
        checkControlAccess()
        audioNotice = ok ? "Mac input changed. Your phone mic is off." :
            accessNeeded ? "" : "Couldn’t switch inputs. Check the device and make sure Skydive is muted."
        if ok { message = "" }
    }

    private func restoreDevices(inputUID: String? = nil) {
        guard let directory = Bundle.main.executableURL?.deletingLastPathComponent() else {
            changingAudio = false
            return
        }
        let saved = snapshot
        Task {
            let ok = await Task.detached {
                let child = Process()
                child.executableURL = directory.appendingPathComponent("ScubadiveBridge")
                child.arguments = inputUID.map { ["--set-input", $0] } ?? ["--restore-audio"]
                var env = ProcessInfo.processInfo.environment
                saved.apply(to: &env)
                child.environment = env
                child.standardInput = FileHandle.nullDevice
                child.standardOutput = FileHandle.nullDevice
                child.standardError = FileHandle.nullDevice
                do { try child.run() } catch { return false }
                child.waitUntilExit()
                return child.terminationStatus == 0
            }.value
            if inputUID != nil { inputChanged(ok); return }
            changingAudio = false
            checkControlAccess()
            audioNotice = ok ? "Normal Mac audio is ready." : accessNeeded ? "" : "Check Skydive is muted, then restore audio in Sound settings."
        }
    }

    var busy: Bool { phase != .idle }
    var validCode: Bool { code.utf8.count == 6 && code.utf8.allSatisfy { (48...57).contains($0) } }

    func start() {
        guard !busy, !disconnected, !changingAudio, !storageError, !quitting, desktopActive else { return }
        retry?.cancel()
        if let phone {
            skydive = phone.skydive
            tailnet = phone.tailnet
            screen = false
            if !dryRun { paused = UserDefaults.standard.bool(forKey: "pausePhoneAudio") }
        } else {
            paused = false
            audioNotice = ""
        }
        let current = AudioDevices.snapshot()
        snapshot = .init(inputUID: current.inputUID ?? snapshot.inputUID, outputUID: current.outputUID ?? snapshot.outputUID)
        virtualUID = AudioDevices.preferredUID
        phase = .checking
        message = ""
        Task {
            defer { cleanUp() }
            do {
                guard phase == .checking else { return }
                if !dryRun {
                    guard virtualUID != nil else {
                        message = "Install Scubadive Mic, then restart your Mac. BlackHole 2ch also works."
                        return
                    }
                    if skydive && phone == nil {
                        let bridge = try await run("ScubadiveBridge", ["--pairing-access"])
                        guard phase == .checking else { return }
                        guard bridge.success else {
                            checkControlAccess()
                            message = accessNeeded ? "" : bridge.report.isEmpty ? "Couldn’t check your Skydive setup." : bridge.report
                            return
                        }
                    }
                    if screen {
                        let check = try await run("ScubadiveScreen", ["--request-access"])
                        guard phase == .checking else { return }
                        guard check.success else {
                            message = "Allow Screen Recording in System Settings, then reopen Scubadive. You can also start with screen sharing off."
                            return
                        }
                    }
                }
                guard phase == .checking else { return }
                phase = .waiting
                let target = skydive ? "skydive" : "mac"
                var args = [dryRun ? "test" : target] + (screen && !dryRun ? ["--screen"] : [])
                    + [tailnet ? "--menu-tailscale" : "--menu"]
                if phone != nil {
                    args.append("--restore")
                    if paused { args.append("--paused") }
                } else if remember { args.append("--remember") }
                let result = try await run("scubadive", args, host: true)
                guard !disconnected else { return }
                if phase != .stopping && !result.success {
                    message = tailnet
                        ? "Couldn’t start a private route. Check Tailscale, HTTPS and Serve port 8443."
                        : "The service stopped unexpectedly. Check Skydive and try again."
                } else if phase == .approve || phase == .confirming {
                    message = "Pairing failed or timed out. Start a new session."
                } else if trusted {
                    message = "Phone still trusted. Reconnecting with the microphone off…"
                } else if message.isEmpty {
                    message = "Session ended."
                }
            } catch {
                message = "Couldn’t launch a helper. Rebuild the complete Scubadive app."
            }
        }
    }

    // Only the preflight report is safe to show. The host writes credentials
    // to stderr, so consume its events directly without retaining a log.
    private func run(_ name: String, _ arguments: [String], host: Bool = false)
        async throws -> (success: Bool, report: String) {
        guard let directory = Bundle.main.executableURL?.deletingLastPathComponent()
            else { throw CocoaError(.fileNoSuchFile) }
        let child = Process()
        child.executableURL = directory.appendingPathComponent(name)
        child.arguments = arguments
        var env = ProcessInfo.processInfo.environment
        env["PATH"] = "/usr/bin:/bin:/usr/sbin:/sbin:/opt/homebrew/bin:/usr/local/bin"
        env["SCUBADIVE_AUDIO_UID"] = virtualUID
        env[ScreenPrivacy.environmentKey] = String(decoding: try JSONEncoder().encode(ScreenPrivacy.current.apps), as: UTF8.self)
        snapshot.apply(to: &env)
        let clips = Pipe()
        if host { env["SCUBADIVE_TEST_PIPE"] = "1" }
        child.environment = env
        let output = Pipe()
        if host {
            let pipe = Pipe()
            input = pipe.fileHandleForWriting
            child.standardInput = pipe
            child.standardOutput = clips
            child.standardError = output
        } else {
            child.standardInput = FileHandle.nullDevice
            child.standardOutput = output
            child.standardError = FileHandle.nullDevice
        }
        try child.run()
        process = child
        if host {
            let handle = clips.fileHandleForReading
            Task.detached { [weak self] in
                while let pcm = try? Self.readClip(handle) {
                    await self?.receiveClip(pcm, from: child)
                }
            }
        }
        if host, let phone {
            do { try input?.write(contentsOf: Data((phone.key + "\n").utf8)) }
            catch { stop() }
        }
        var report = [String]()
        do {
            for try await line in output.fileHandleForReading.bytes.lines {
                if host { event(line) }
                else if report.count < 4 { report.append(line) }
            }
        } catch {
            stop()
        }
        let success = await Task.detached {
            child.waitUntilExit()
            return child.terminationStatus == 0
        }.value
        process = nil
        return (success, report.joined(separator: "\n"))
    }

    private func event(_ line: String) {
        if line == "SCUBA forget" {
            if trusted { forget() }
            if !storageError { message = "Session ended." }
            return
        }
        guard phase != .stopping else { return }
        if line.hasPrefix("SCUBA host "), !tailnet, relay == nil {
            relay = Relay(String(line.dropFirst("SCUBA host ".count))) { [weak self] in
                self?.relayFailed()
            }
            guard let grant = relay?.live else { relayFailed(); return }
            configurePhoneLive?(grant)
            grant.active = { [weak self, weak grant] in
                guard let self, let grant, self.relay?.live === grant, self.online, self.phase == .paired,
                      !self.disconnected, !self.quitting, self.desktopActive else { return false }
                let display = CGMainDisplayID()
                return CGDisplayIsActive(display) != 0 && CGDisplayIsAsleep(display) == 0
            }
            grant.trustedKey = { [weak self] in
                guard let self, self.trusted, !self.storageError,
                      let phone = self.phone, phone.valid, !phone.tailnet else { return nil }
                return phone.key
            }
            grant.onDisconnect = { [weak self, weak grant] in
                guard let self, let grant, self.relay?.live === grant else { return }
                self.markOffline()
            }
        } else if line.hasPrefix("SCUBA manual "), phase == .waiting, !tailnet {
            let manual = String(line.dropFirst("SCUBA manual ".count))
            if manual.range(of: #"^[a-f0-9]{20}$"#, options: .regularExpression) != nil {
                invitation = manual
            }
        } else if line.hasPrefix("SCUBA invite "), phase == .waiting {
            let invite = String(line.dropFirst("SCUBA invite ".count))
            let pattern = tailnet
                ? #"^https://[a-zA-Z0-9.-]+\.ts\.net:8443/?#[a-f0-9]{64}$"#
                : #"^https://scubadive\.dev/pair#[a-f0-9]{64}$"#
            guard invite.range(of: pattern, options: .regularExpression) != nil,
                  let image = Self.makeQR(invite) else {
                message = "Couldn’t create the pairing code."
                stop()
                return
            }
            if tailnet { invitation = invite }
            qr = image
            if dryRun { print("Self-test: generated a private QR code.") }
            phase = .scan
        } else if line == "SCUBA approve", phase == .scan {
            if dryRun { print("Self-test: received a pairing request over WebRTC.") }
            clearInvitation()
            qr = nil
            phase = .approve
        } else if line.hasPrefix("SCUBA trust ") {
            rememberPhone(String(line.dropFirst("SCUBA trust ".count)))
        } else if line == "SCUBA restored", trusted, phase == .waiting {
            phase = .paired
            message = ""
        } else if line == "SCUBA heartbeat", phase == .paired {
            heartbeat()
        } else if line == "SCUBA disconnected", phase == .paired {
            markOffline()
            clearSharing()
            message = ""
            audioNotice = ""
        } else if line == "SCUBA audio-paused", phase == .paired {
            paused = true
            if dryRun { changingAudio = false; return }
            if trusted { UserDefaults.standard.set(true, forKey: "pausePhoneAudio") }
            restoreDevices()
        } else if line == "SCUBA audio-resumed", phase == .paired {
            paused = false
            if dryRun { changingAudio = false; return }
            UserDefaults.standard.removeObject(forKey: "pausePhoneAudio")
            changingAudio = false
            audioNotice = "Tap the mic on your phone to speak."
        } else if line == "SCUBA paired" {
            heartbeat()
            if dryRun { print("Self-test: confirmed the phone. No Mac audio or display connected.") }
            qr = nil
            code = ""
            phase = .paired
        } else if phase == .paired && (line == "SCUBA screen-on" || line == "SCUBA screen-off") {
            screen = line == "SCUBA screen-on"
            changingScreen = false
            relay?.setSharing(screen)
        } else if phase == .paired && line == "SCUBA screen-denied" {
            changingScreen = false
            screenError = "Couldn’t start sharing. Check Screen Recording in System Settings, then try again."
        } else if line == "SCUBA launcher-busy" && phase == .paired {
            message = "Skydive is already listening or connecting. Choose Mute Skydive on your phone, then tap the mic again."
        } else if line == "SCUBA input-changed" || line == "SCUBA input-denied" {
            inputChanged(line == "SCUBA input-changed")
        } else if line == "SCUBA access-denied" {
            accessNeeded = true
            message = ""
        } else if line == "SCUBA input-unavailable" {
            message = "Couldn’t select " + microphone + ". Check the driver and reconnect."
        } else if line == "SCUBA connection-failed" {
            message = "Skydive didn’t start listening. Check its connection and account access, then try again."
        } else if line == "SCUBA launcher-unavailable" && phase == .paired {
            message = "Couldn’t find Skydive’s mic button. Show the English launcher and try again."
        } else if line == "SCUBA voice-test" && phase == .paired {
            deleteRecording()
        } else if line == "SCUBA voice-ready" && phase == .paired {
            recording?.stop()
            message = ""
            audioNotice = ""
        } else if line == "SCUBA ended" {
            if phase == .confirming || phase == .approve { message = "Pairing failed or expired." }
            phase = .stopping
        }
    }

    private static func makeQR(_ invite: String) -> NSImage? {
        let generator = CIFilter.qrCodeGenerator()
        generator.message = Data(invite.utf8)
        generator.correctionLevel = "M"
        guard let image = generator.outputImage?.transformed(by: .init(scaleX: 8, y: 8)),
              let bitmap = CIContext().createCGImage(image, from: image.extent) else { return nil }
        return NSImage(cgImage: bitmap, size: image.extent.size)
    }

    func approve() {
        guard phase == .approve, validCode, let input else { return }
        phase = .confirming
        defer { code = "" }
        do { try input.write(contentsOf: Data((code + "\n").utf8)) }
        catch { stop() }
    }

    func toggleScreen() {
        guard phase == .paired, !dryRun, !changingScreen, let input else { return }
        changingScreen = true
        screenError = ""
        let command = screen ? "screen-off" : "screen-on"
        do { try input.write(contentsOf: Data((command + "\n").utf8)) }
        catch {
            // If the host can no longer accept a revocation, shut it down.
            message = "Lost contact with the Mac helper."
            stop()
        }
    }

    private func relayFailed() {
        guard busy && phase != .stopping else { return }
        message = "The embedded WebRTC page stopped. Retry or use Tailscale."
        stop()
    }

    func stop(unpair: Bool = false) {
        guard busy && phase != .stopping else { return }
        deleteRecording()
        phase = .stopping
        clearInvitation()
        qr = nil
        code = ""
        relay?.close(unpair: unpair || !trusted)
        relay = nil
        if let process, process.isRunning { process.terminate() }
        try? input?.close()
        input = nil
    }

    func quit() -> NSApplication.TerminateReply {
        guard busy else { return .terminateNow }
        quitting = true
        stop()
        return .terminateLater
    }

    private func cleanUp() {
        markOffline()
        try? input?.close()
        input = nil
        relay?.close(unpair: false)
        relay = nil
        clearInvitation()
        qr = nil
        code = ""
        clearSharing()
        changingAudio = false
        phase = .idle
        scheduleRetry()
        if quitting { NSApp.reply(toApplicationShouldTerminate: true) }
    }
}
