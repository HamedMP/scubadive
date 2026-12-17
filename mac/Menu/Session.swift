import AppKit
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
    private var activity: NSObjectProtocol?
    private var quitting = false

    private init() { signal(SIGPIPE, SIG_IGN) }

    var busy: Bool { phase != .idle }
    var validCode: Bool { code.utf8.count == 6 && code.utf8.allSatisfy { (48...57).contains($0) } }

    func start() {
        guard !busy else { return }
        phase = .checking
        message = ""
        Task {
            defer { cleanUp() }
            do {
                guard phase == .checking else { return }
                if !dryRun {
                    if skydive {
                        let bridge = try await run("ScubadiveBridge", ["--pairing-access"])
                        guard phase == .checking else { return }
                        guard bridge.success else {
                            message = bridge.report.isEmpty ? "Couldn’t check your Skydive setup." : bridge.report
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
                activity = ProcessInfo.processInfo.beginActivity(
                    options: [.userInitiated, .idleSystemSleepDisabled],
                    reason: "Scubadive phone connection")
                let target = skydive ? "skydive" : "mac"
                let args = [dryRun ? "test" : target] + (screen && !dryRun ? ["--screen"] : [])
                    + [tailnet ? "--menu-tailscale" : "--menu"]
                let result = try await run("scubadive", args, host: true)
                if phase != .stopping && !result.success {
                    message = tailnet
                        ? "Couldn’t start a private route. Check Tailscale, HTTPS and Serve port 8443."
                        : "The service stopped unexpectedly. Check Skydive and try again."
                } else if phase == .approve || phase == .confirming {
                    message = "Pairing failed or timed out. Start a new session."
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
        child.environment = env
        let output = Pipe()
        if host {
            let pipe = Pipe()
            input = pipe.fileHandleForWriting
            child.standardInput = pipe
            child.standardOutput = FileHandle.nullDevice
            child.standardError = output
        } else {
            child.standardInput = FileHandle.nullDevice
            child.standardOutput = output
            child.standardError = FileHandle.nullDevice
        }
        try child.run()
        process = child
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
        guard phase != .stopping else { return }
        if line.hasPrefix("SCUBA host "), !tailnet, relay == nil {
            relay = Relay(String(line.dropFirst("SCUBA host ".count))) { [weak self] in
                self?.relayFailed()
            }
            if relay == nil { relayFailed() }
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
        } else if line == "SCUBA paired" {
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
            message = "Skydive is already listening or connecting. Mute it here on your Mac, then tap the phone mic again."
        } else if line == "SCUBA launcher-unavailable" && phase == .paired {
            message = "Open Skydive and leave it muted. Tap the phone mic again. You’re still paired."
        } else if line == "SCUBA voice-ready" && phase == .paired {
            message = ""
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
            message = "Lost contact with the Mac helper. Pair again."
            stop()
        }
    }

    private func relayFailed() {
        guard busy && phase != .stopping else { return }
        message = "The embedded WebRTC page stopped. Retry or use Tailscale."
        stop()
    }

    func stop() {
        guard busy && phase != .stopping else { return }
        phase = .stopping
        clearInvitation()
        qr = nil
        code = ""
        relay?.close()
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
        if let activity { ProcessInfo.processInfo.endActivity(activity) }
        activity = nil
        try? input?.close()
        input = nil
        relay?.close()
        relay = nil
        clearInvitation()
        qr = nil
        code = ""
        screen = false
        changingScreen = false
        screenError = ""
        phase = .idle
        if quitting { NSApp.reply(toApplicationShouldTerminate: true) }
    }
}
