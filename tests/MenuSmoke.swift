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
        session.start()
        for _ in 0..<(web ? 1500 : 600) {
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
            if web {
                if FileManager.default.fileExists(atPath: folder.appendingPathComponent("stop").path) { break }
                if session.phase == .paired && !confirmed {
                    guard session.code.isEmpty, session.qr == nil, !session.screen else { break }
                    confirmed = true
                    try? "ok".write(to: folder.appendingPathComponent("paired"), atomically: true, encoding: .utf8)
                }
                if session.phase == .idle {
                    exit(confirmed && session.message == "Session ended." ? 0 : 1)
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
