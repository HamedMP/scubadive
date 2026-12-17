import AVFoundation
import Foundation

// One converter per tap preserves audio phase between hardware buffers.
final class Packetizer {
    private let converter: AVAudioConverter
    private let output: AVAudioPCMBuffer
    private var bytes = Data()
    private var peak = 0

    init(_ input: AVAudioFormat) throws {
        guard input.sampleRate > 0, input.channelCount > 0,
              let format = AVAudioFormat(commonFormat: .pcmFormatInt16, sampleRate: 24_000,
                                         channels: 1, interleaved: false),
              let converter = AVAudioConverter(from: input, to: format),
              let buffer = AVAudioPCMBuffer(pcmFormat: format, frameCapacity: 4096) else {
            throw MicError.unavailable
        }
        self.converter = converter
        self.output = buffer
        bytes.reserveCapacity(3840)
    }

    func process(_ input: AVAudioPCMBuffer, emit: (Data, Double) -> Void) {
        var provided = false
        // Some devices provide a longer hardware buffer than requested.
        // Pull all available converted samples without replaying the input.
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
                return input
            }
            guard status != .error, output.frameLength > 0, let samples = output.int16ChannelData?[0] else { return }
            for i in 0..<Int(output.frameLength) {
                let value = samples[i]
                peak = max(peak, abs(Int(value)))
                bytes.append(UInt8(truncatingIfNeeded: value))
                bytes.append(UInt8(truncatingIfNeeded: value >> 8))
                if bytes.count == 3840 {
                    emit(bytes, Double(peak) / 32768)
                    bytes.removeAll(keepingCapacity: true)
                    peak = 0
                }
            }
            if status != .haveData { return }
        }
    }
}

enum MicError: LocalizedError {
    case unavailable
    case audioSession(Int)
    case engine(Int)

    var errorDescription: String? {
        switch self {
        case .unavailable: return "No usable iPhone mic input. Check your audio route and tap again."
        case .audioSession(let code): return "iPhone mic unavailable (\(code)). End other calls or recording, then tap again."
        case .engine(let code): return "iPhone input failed (\(code)). Check your headset or switch to the phone mic."
        }
    }
}
