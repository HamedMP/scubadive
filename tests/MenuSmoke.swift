import AppKit
import CoreImage

@main @MainActor struct Smoke {
    static func decode(_ session: Session) -> String? {
        guard let bits = session.qr?.tiffRepresentation, let image = CIImage(data: bits),
              let detector = CIDetector(ofType: CIDetectorTypeQRCode, context: nil, options: nil),
              let qr = detector.features(in: image).first as? CIQRCodeFeature else { return nil }
        return qr.messageString
    }

    static func main() {
        let app = NSApplication.shared
        app.setActivationPolicy(.prohibited)
        Task { await run() }
        app.run()
    }

    static func run() async {
        let session = Session.shared
        guard session.dryRun, CommandLine.arguments.count == 3 else { exit(2) }
        let folder = URL(fileURLWithPath:CommandLine.arguments[2])
        let answer = folder.appendingPathComponent("scuba-test-answer")
        let result = folder.appendingPathComponent("scuba-test-result")
        let invite = folder.appendingPathComponent("scuba-test-invite")
        let web = FileManager.default.fileExists(atPath: folder.appendingPathComponent("web").path)
        var confirmed = false
        var scanned = false
        let restart = folder.appendingPathComponent("scuba-test-restart")
        var restoring = false
        var manuallyStopped = false
        session.remember = true // --self-test stores only in process memory
        session.start()
        for _ in 0..<2200 {
            try? await Task.sleep(for:.milliseconds(100))
            if session.phase == .scan && !scanned {
                guard let url = decode(session) else { print("Failed to decode QR"); break }
                try? url.write(to:invite,atomically:true,encoding:.utf8)
                scanned = true
                print("Menu QR decoded")
            }
            if session.phase == .approve, let code = try? String(contentsOf:answer, encoding:.utf8) {
                try? FileManager.default.removeItem(at: answer)
                session.code = code
                session.approve()
            }
            if session.phase == .paired, FileManager.default.fileExists(atPath: restart.path) {
                try? FileManager.default.removeItem(at: restart)
                guard session.trusted else { break }
                restoring = true
                session.stop()
            } else if restoring && session.phase == .paired {
                guard session.trusted, !session.screen, session.qr == nil else { break }
                restoring = false
                try? "ok".write(to: folder.appendingPathComponent("scuba-test-restored"), atomically: true, encoding: .utf8)
            }
            if session.recordingDuration > 0 {
                let duration = session.recordingDuration
                guard web ? (4.0...5.05).contains(duration) : abs(duration - 0.4) < 0.01 else { exit(1) }
                session.deleteRecording()
                guard session.recordingDuration == 0 else { exit(1) }
                try? "ok".write(to: folder.appendingPathComponent("scuba-test-clip"), atomically: true, encoding: .utf8)
            }
            if web {
                if FileManager.default.fileExists(atPath: folder.appendingPathComponent("stop").path) { break }
                if session.phase == .paired && !confirmed {
                    guard session.code.isEmpty, session.qr == nil, !session.screen else { break }
                    confirmed = true
                    try? "ok".write(to: folder.appendingPathComponent("paired"), atomically: true, encoding: .utf8)
                }
                if session.phase == .paired {
                    for (name, paused) in [("pause", true), ("resume", false)] {
                        let request = folder.appendingPathComponent(name)
                        guard FileManager.default.fileExists(atPath: request.path), !session.changingAudio else { continue }
                        if session.paused == paused {
                            try? FileManager.default.removeItem(at: request)
                            try? "ok".write(to: folder.appendingPathComponent(name + "-ok"), atomically: true, encoding: .utf8)
                        } else { session.audioButton() }
                    }
                }
                let stop = folder.appendingPathComponent("disconnect")
                if session.phase == .paired, FileManager.default.fileExists(atPath: stop.path) {
                    try? FileManager.default.removeItem(at: stop)
                    manuallyStopped = true
                    session.disconnect()
                }
                if manuallyStopped && session.phase == .idle {
                    guard session.disconnected && session.trusted && !session.screen && !session.online else { break }
                    try? "ok".write(to: folder.appendingPathComponent("disconnected"), atomically: true, encoding: .utf8)
                    if FileManager.default.fileExists(atPath: folder.appendingPathComponent("reconnect").path) {
                        session.reconnect()
                        guard !session.disconnected else { break }
                        manuallyStopped = false
                    }
                    continue
                }
                if session.phase == .idle && !restoring {
                    exit(confirmed && !session.trusted && session.message == "Session ended." ? 0 : 1)
                }
                continue
            }
            if let text = try? String(contentsOf:result, encoding:.utf8) {
                print("Simulator result",text)
                session.stop()
                exit(text == "PASS" ? 0 : 1)
            }
            if session.phase == .idle && (!scanned || session.message.contains("embedded")) { print("Setup failed", session.message); break }
        }
        print("Test stopped in",session.phase,session.message)
        session.stop()
        exit(1)
    }
}
