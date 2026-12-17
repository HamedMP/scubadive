import AVFoundation
import Foundation

// Exercise the iPhone's actual converter and packet boundaries without a mic.
@main
struct PacketizerSmoke {
    static func main() throws {
        for rate in [16_000.0, 24_000, 44_100, 48_000] {
            for channels: AVAudioChannelCount in [1, 2] {
                try check(rate, channels, amplitude: 0.25)
                try check(rate, channels, amplitude: 0)
            }
        }
        print("Verified 80 ms mono PCM packets from 16, 24, 44.1 and 48 kHz mono/stereo inputs")
    }

    static func check(_ rate: Double, _ channels: AVAudioChannelCount, amplitude: Float) throws {
        let format = AVAudioFormat(standardFormatWithSampleRate: rate, channels: channels)!
        let packetizer = try Packetizer(format)
        let input = AVAudioPCMBuffer(pcmFormat: format, frameCapacity: 1024)!
        var offset = 0
        var packets = 0
        // One second contains 12 complete 80 ms packets plus a partial packet.
        while offset < Int(rate) {
            let count = min(1024, Int(rate) - offset)
            input.frameLength = AVAudioFrameCount(count)
            for i in 0..<count {
                let value = amplitude * Float(sin(2 * .pi * 440 * Double(offset + i) / rate))
                for channel in 0..<Int(channels) { input.floatChannelData![channel][i] = value }
            }
            packetizer.process(input) { bytes, level in
                precondition(bytes.count == 3840)
                if amplitude == 0 {
                    precondition(level < 0.001)
                } else {
                    precondition((0.24...0.26).contains(level))
                    let samples = bytes.withUnsafeBytes { raw in
                        stride(from: 0, to: raw.count, by: 2).map {
                            Int16(littleEndian: raw.loadUnaligned(fromByteOffset: $0, as: Int16.self))
                        }
                    }
                    precondition(samples.max()! > 7800 && samples.min()! < -7800)
                }
                packets += 1
            }
            offset += count
        }
        precondition(packets == 12, "Unexpected packet count at \(rate) Hz: \(packets)")
    }
}
