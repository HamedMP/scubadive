import AVFoundation
import Foundation

private enum LiveAudioError: LocalizedError {
    case unavailable
    var errorDescription: String? { "Check the Mac microphone and speaker selection, then reconnect." }
}

// AVAudioEngine calls the tap serially outside the main actor. Only the tap
// accesses the converter. Mute changes invalidate buffered and in-flight audio.
private final class LiveInput {
    struct Packet {
        let data: Data
        let generation: UInt64
    }

    private let converter: AVAudioConverter
    private let output: AVAudioPCMBuffer
    private let gate = NSLock()
    private var muted = false
    private var generation: UInt64 = 0
    private var convertedGeneration: UInt64 = 0
    let packets = AsyncThrowingStream<Packet, Error>.makeStream(bufferingPolicy: .bufferingNewest(4))

    init(_ input: AVAudioFormat) throws {
        guard input.sampleRate > 0, input.channelCount > 0,
              let pcm = AVAudioFormat(commonFormat: .pcmFormatInt16, sampleRate: 24_000,
                                      channels: 1, interleaved: false),
              let converter = AVAudioConverter(from: input, to: pcm),
              let output = AVAudioPCMBuffer(pcmFormat: pcm, frameCapacity: 4096) else {
            throw LiveAudioError.unavailable
        }
        self.converter = converter
        self.output = output
    }

    func setMuted(_ value: Bool) {
        gate.withLock {
            if muted != value {
                muted = value
                generation &+= 1
            }
        }
    }

    var activeGeneration: UInt64? { gate.withLock { muted ? nil : generation } }

    func install(_ node: AVAudioInputNode) {
        node.installTap(onBus: 0, bufferSize: 1024, format: converter.inputFormat) { [weak self] buffer, _ in
            guard let self else { return }
            do { try self.convert(buffer) { self.packets.continuation.yield($0) } }
            catch { self.packets.continuation.finish(throwing: error) }
        }
    }

    func convert(_ buffer: AVAudioPCMBuffer, emit: (Packet) -> Void) throws {
        guard let token = activeGeneration else { return }
        if convertedGeneration != token {
            // The first tap after unmute can straddle the muted interval.
            converter.reset()
            convertedGeneration = token
            return
        }
        var provided = false
        while true {
            output.frameLength = 0
            var error: NSError?
            let status = converter.convert(to: output, error: &error) { _, flag in
                if provided {
                    flag.pointee = .noDataNow
                    return nil
                }
                provided = true
                flag.pointee = .haveData
                return buffer
            }
            guard status != .error, let samples = output.int16ChannelData?[0] else {
                throw LiveAudioError.unavailable
            }
            guard output.frameLength > 0 else { return }
            // Native Int16 is little-endian on macOS.
            emit(Packet(data: Data(bytes: samples, count: Int(output.frameLength) * 2), generation: token))
            if status != .haveData { return }
        }
    }
}

@MainActor final class LiveAudio {
    private var engine: AVAudioEngine?
    private var captureEngine: AVAudioEngine?
    private var player: AVAudioPlayerNode?
    private var input: LiveInput?
    private var reader: Task<Void, Never>?
    private var observers: [NSObjectProtocol] = []
    private var onError: (@MainActor () -> Void)?
    private var queuedFrames = 0
    private var queuedBuffers = 0
    private static let limit = 60 * 24_000
    private static let speaker = AVAudioFormat(standardFormatWithSampleRate: 24_000, channels: 1)!

    private(set) var usingFallback = false
    var quietReplies = false {
        didSet {
            if quietReplies { player?.stop() }
        }
    }

    var muted = false {
        didSet { input?.setMuted(muted) }
    }

    func start(onPacket: @escaping @MainActor (Data) -> Void,
               onError: @escaping @MainActor () -> Void) async throws {
        stop()
        let pinned = AudioDevices.useBuiltInMic
        guard AudioDevices.canPlayRecording, let uid = pinned ? AudioDevices.builtInUID : AudioDevices.currentInput,
              let speaker = AudioDevices.currentOutput else { throw LiveAudioError.unavailable }
        // VoiceProcessingIO manages its own aggregate route and can silently
        // follow the default input. Use a device-bound input for pinned calls.
        let processing = !pinned && uid == AudioDevices.builtInUID
        usingFallback = false
        // A failed VoiceProcessingIO unit can leave its graph unusable. Retry
        // once on a fresh audio graph, without changing either device.
        for voice in processing ? [true, false] : [false] {
            try Task.checkCancellation()
            guard (pinned ? AudioDevices.builtInUID : AudioDevices.currentInput) == uid, AudioDevices.currentOutput == speaker else {
                throw LiveAudioError.unavailable
            }
            do {
                try open(voice: voice, pinned: pinned, uid: uid, speaker: speaker, onPacket: onPacket, onError: onError)
                usingFallback = processing && !voice
                return
            } catch {
                stop()
                if !voice { throw error }
                // Core Audio tears down the failed aggregate device asynchronously.
                // Reopening immediately can fail with !dev even on built-in audio.
                try await Task.sleep(for: .milliseconds(450))
            }
        }
        throw LiveAudioError.unavailable
    }

    private func open(voice: Bool, pinned: Bool, uid: String, speaker: String,
                      onPacket: @escaping @MainActor (Data) -> Void,
                      onError: @escaping @MainActor () -> Void) throws {
        let engine = AVAudioEngine()
        // The built-in mic is input-only. Binding a duplex graph to it
        // can leave the speaker node with zero channels.
        let capture = pinned ? AVAudioEngine() : engine
        let node = capture.inputNode
        if pinned {
            guard let id = AudioDevices.builtInInputID else { throw LiveAudioError.unavailable }
            try node.auAudioUnit.setDeviceID(id)
        }
        if voice { try node.setVoiceProcessingEnabled(true) }
        let output = engine.outputNode.outputFormat(forBus: 0)
        guard output.channelCount > 0, output.sampleRate > 0 else { throw LiveAudioError.unavailable }
        let format = node.outputFormat(forBus: 0)
        let input = try LiveInput(format)
        input.setMuted(muted)
        let player = AVAudioPlayerNode()
        engine.attach(player)
        engine.connect(player, to: engine.mainMixerNode, format: Self.speaker)
        self.engine = engine
        self.captureEngine = capture
        self.player = player
        self.input = input
        self.onError = onError
        input.install(node)
        engine.prepare()
        do {
            try engine.start()
            if pinned { try capture.start() }
        } catch { stop(); throw error }
        // End on a route change instead of silently capturing another mic.
        let observedEngines: [AVAudioEngine] = pinned ? [engine, capture] : [engine]
        observers = observedEngines.map { engine in
            NotificationCenter.default.addObserver(forName: .AVAudioEngineConfigurationChange,
                                                         object: engine, queue: nil) { [weak self, weak engine] _ in
                Task { @MainActor in
                    guard let self, let engine, self.engine === engine || self.captureEngine === engine else { return }
                    // Binding AUHAL can post a delayed configuration notification
                    // for the very device we just opened. Check the actual route.
                    if pinned, self.captureEngine === engine, engine.isRunning,
                       engine.inputNode.auAudioUnit.deviceID == AudioDevices.builtInInputID,
                       engine.inputNode.outputFormat(forBus: 0) == format,
                       AudioDevices.currentOutput == speaker { return }
                    self.fail()
                }
            }
        }
        let correctInput = pinned ? node.auAudioUnit.deviceID == AudioDevices.builtInInputID : AudioDevices.currentInput == uid
        guard correctInput, AudioDevices.currentOutput == speaker, engine.isRunning, capture.isRunning else {
            stop()
            throw LiveAudioError.unavailable
        }
        reader = Task { [weak self] in
            do {
                for try await packet in input.packets.stream {
                    guard self?.input === input else { return }
                    if packet.generation == input.activeGeneration { onPacket(packet.data) }
                }
            } catch {
                if self?.input === input { self?.fail() }
            }
        }
    }

    private static func decode(_ data: Data) -> AVAudioPCMBuffer? {
        guard !data.isEmpty, data.count.isMultiple(of: 2), data.count <= 2 * limit,
              let buffer = AVAudioPCMBuffer(pcmFormat: speaker, frameCapacity: UInt32(data.count / 2)),
              let samples = buffer.floatChannelData?[0] else { return nil }
        buffer.frameLength = buffer.frameCapacity
        data.withUnsafeBytes { (bytes: UnsafeRawBufferPointer) in
            for index in 0..<Int(buffer.frameLength) {
                let raw = bytes.loadUnaligned(fromByteOffset: index * 2, as: Int16.self)
                samples[index] = Float(Int16(littleEndian: raw)) / 32768
            }
        }
        return buffer
    }

    func play(_ data: Data) {
        guard !quietReplies, let player, !data.isEmpty else { return }
        let frames = data.count / 2
        // Live can deliver an utterance faster than playback. Shed excess
        // backlog without reporting a hardware route failure.
        guard frames <= Self.limit - queuedFrames, queuedBuffers < 4096 else { return }
        guard engine?.isRunning == true, let buffer = Self.decode(data) else {
            fail()
            return
        }
        queuedFrames += frames
        queuedBuffers += 1
        player.scheduleBuffer(buffer, completionCallbackType: .dataPlayedBack) { [weak self, weak player] _ in
            Task { @MainActor in
                guard let self, let player, self.player === player else { return }
                self.queuedFrames -= frames
                self.queuedBuffers -= 1
            }
        }
        if !player.isPlaying { player.play() }
    }

    private func fail() {
        let report = onError
        stop()
        report?()
    }

    func stop() {
        for observer in observers { NotificationCenter.default.removeObserver(observer) }
        observers.removeAll()
        onError = nil
        reader?.cancel()
        reader = nil
        input?.packets.continuation.finish()
        input = nil
        player?.stop()
        player = nil
        captureEngine?.inputNode.removeTap(onBus: 0)
        if captureEngine !== engine { captureEngine?.stop() }
        captureEngine = nil
        engine?.stop()
        engine = nil
        queuedFrames = 0
        queuedBuffers = 0
    }

    // Exercises both directions without creating an engine or touching a device.
    static func selfTest() throws {
        guard let format = AVAudioFormat(standardFormatWithSampleRate: 48_000, channels: 2),
              let source = AVAudioPCMBuffer(pcmFormat: format, frameCapacity: 2048),
              let channels = source.floatChannelData else { throw LiveAudioError.unavailable }
        source.frameLength = source.frameCapacity
        for channel in 0..<2 {
            for i in 0..<2048 { channels[channel][i] = 0.25 }
        }
        let input = try LiveInput(format)
        var pcm = Data()
        for _ in 0..<4 { try input.convert(source) { pcm.append($0.data) } }
        guard (7600...8200).contains(pcm.count), let rendered = decode(pcm),
              let samples = rendered.floatChannelData?[0], abs(samples[512] - 0.25) < 0.01,
              decode(Data([0])) == nil,
              let edges = decode(Data([0, 128, 255, 127])),
              let pair = edges.floatChannelData?[0], pair[0] == -1, pair[1] > 0.999 else {
            throw LiveAudioError.unavailable
        }
        pcm.removeAll()
        input.setMuted(true)
        try input.convert(source) { pcm.append($0.data) }
        input.setMuted(false)
        try input.convert(source) { pcm.append($0.data) }
        guard pcm.isEmpty else { throw LiveAudioError.unavailable }
        try input.convert(source) { pcm.append($0.data) }
        guard !pcm.isEmpty else { throw LiveAudioError.unavailable }
    }
}
