import AVFoundation
import Foundation

@MainActor final class Microphone {
    private var engine: AVAudioEngine?
    private var activated = false
    private var generation = UUID()
    private var hasInput = false
    private var tapID = UUID()

    // Start the local input first. Hardware activation and Bluetooth route
    // negotiation must never consume the Mac's 1.5-second audio watchdog.
    // Wait for a complete converted packet, then discard it. Nothing is sent
    // until the host acknowledges this specific microphone turn.
    func prepare(onFrame: @escaping @MainActor (Data, Double) -> Void) async throws {
        stop()
        let id = generation
        for attempt in 0...1 {
            do {
                try start(id: id, duplex: attempt == 0, onFrame: onFrame)
                let deadline = ContinuousClock.now + .seconds(2)
                while generation == id, !hasInput, ContinuousClock.now < deadline {
                    try await Task.sleep(for: .milliseconds(20))
                }
                guard generation == id else { throw CancellationError() }
                guard hasInput else { throw MicError.unavailable }
                return
            } catch {
                guard generation == id else { throw CancellationError() }
                stopEngine()
                if attempt == 1 { throw error }
                // Retry a transient input-route change with a fresh engine.
                try await Task.sleep(for: .milliseconds(180))
                guard generation == id else { throw CancellationError() }
            }
        }
    }

    private func start(id: UUID, duplex: Bool,
                       onFrame: @escaping @MainActor (Data, Double) -> Void) throws {
        let session = AVAudioSession.sharedInstance()
        hasInput = false
        do {
            let category: AVAudioSession.Category = duplex ? .playAndRecord : .record
            #if compiler(>=6.2)
            try session.setCategory(category, mode: .default, options: [.allowBluetoothHFP])
            #else
            try session.setCategory(category, mode: .default, options: [.allowBluetooth])
            #endif
            try session.setActive(true)
            activated = true
        } catch {
            throw MicError.audioSession((error as NSError).code)
        }
        let engine = AVAudioEngine()
        let node = engine.inputNode
        let format = node.outputFormat(forBus: 0)
        let packetizer = try Packetizer(format)
        self.engine = engine
        let token = UUID()
        tapID = token
        node.installTap(onBus: 0, bufferSize: 1024, format: format) { [weak self] buffer, _ in
            packetizer.process(buffer) { data, level in
                let created = ProcessInfo.processInfo.systemUptime
                Task { @MainActor [weak self] in
                    guard let self, self.generation == id, self.tapID == token,
                          ProcessInfo.processInfo.systemUptime - created < 0.16 else { return }
                    self.hasInput = true
                    onFrame(data, level)
                }
            }
        }
        engine.prepare()
        do { try engine.start() }
        catch { throw MicError.engine((error as NSError).code) }
    }

    func stop() {
        generation = UUID()
        stopEngine()
    }

    private func stopEngine() {
        tapID = UUID()
        if let engine {
            engine.inputNode.removeTap(onBus: 0)
            engine.stop()
            self.engine = nil
        }
        if activated {
            try? AVAudioSession.sharedInstance().setActive(false, options: .notifyOthersOnDeactivation)
            activated = false
        }
    }
}
