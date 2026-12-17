import AppKit
import CoreImage

@main @MainActor struct Smoke {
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
        var scanned = false
        session.start()
        for _ in 0..<600 {
            try? await Task.sleep(for:.milliseconds(100))
            if session.phase == .scan && !scanned {
                guard let bits = session.qr?.tiffRepresentation, let image = CIImage(data:bits),
                      let detector = CIDetector(ofType:CIDetectorTypeQRCode, context:nil, options:nil),
                      let qr = detector.features(in:image).first as? CIQRCodeFeature,
                      let url = qr.messageString else { print("Failed to decode QR"); break }
                try? url.write(to:invite,atomically:true,encoding:.utf8)
                scanned = true
                print("Menu QR decoded")
            }
            if session.phase == .approve, let code = try? String(contentsOf:answer, encoding:.utf8) {
                try? FileManager.default.removeItem(at: answer)
                session.code = code
                session.approve()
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
