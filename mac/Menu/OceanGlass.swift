import CoreText
import SwiftUI

// Render the three swells and bubble clusters from web/water.js once off
// the main thread. The loop stays in memory and needs no input audio graph.
enum OceanSound {
    static let loop = Task.detached(priority: .utility) { render() }

    static func render() -> Data {
        let rate = 16_000
        let frames = 20 * rate
        var stereo = [Double](repeating: 0, count: frames * 2)
        var seed: UInt32 = 2026
        func random() -> Double {
            seed = seed &* 1664525 &+ 1013904223
            return Double(seed) / 4294967296
        }
        let radians = 2 * Double.pi / Double(rate)
        let bands = [(180.0, 0.084, -0.5, 0.65), (265.0, 0.063, 0.52, 0.45), (790.0, 0.135, 0.0, 0.085)]
        for (hz, speed, pan, level) in bands {
            var bass = 0.0, wave = 0.0, filtered = 0.0
            for i in 0..<frames {
                let noise = random() * 2 - 1
                bass += 55 * radians * (noise - bass)
                let cutoff = hz * radians * (1 + 0.45 * sin(speed * radians * Double(i)))
                wave += cutoff * (noise - bass - wave)
                filtered += cutoff * (wave - filtered)
                stereo[2 * i] += filtered * level * (1 - pan)
                stereo[2 * i + 1] += filtered * level * (1 + pan)
            }
        }
        var start = 0.5
        while start < 19 {
            let pan = random() * 1.5 - 0.75
            for _ in 0..<(2 + Int(random() * 5)) {
                let offset = Int((start + random() * 0.55) * Double(rate))
                let hz = 320 + random() * 620
                let level = 0.012 + random() * 0.02
                var phase = 0.0
                for i in 0..<(rate * 14 / 100) {
                    let t = Double(i) / Double(rate)
                    phase += hz * radians * pow(1.36, min(t / 0.095, 1))
                    let sample = level * sin(phase) * min(t / 0.006, exp(-55 * (t - 0.006)))
                    stereo[2 * (offset + i)] += sample * (1 - pan)
                    stereo[2 * (offset + i) + 1] += sample * (1 + pan)
                }
            }
            start += 2.4 + random() * 4.9
        }
        // Fade both ends to zero to eliminate the seam when looping.
        var pcm = [Int16]()
        pcm.reserveCapacity(stereo.count)
        for (index, sample) in stereo.enumerated() {
            let edge = min(index / 2, frames - 1 - index / 2)
            let gain = min(1, Double(edge) / 480)
            pcm.append(Int16(clamping: Int(sample * gain * 8192)).littleEndian)
        }
        let bytes = UInt32(pcm.count * 2)
        var wav = Data("RIFF".utf8)
        func append(_ value: UInt32) {
            var number = value.littleEndian
            withUnsafeBytes(of: &number) { wav.append(contentsOf: $0) }
        }
        append(36 + bytes)
        wav.append(contentsOf: "WAVEfmt ".utf8)
        append(16)
        append(1 | (2 << 16)) // PCM, stereo
        append(UInt32(rate))
        append(UInt32(rate * 4))
        append(4 | (16 << 16)) // four bytes per frame, 16 bits per sample
        wav.append(contentsOf: "data".utf8)
        append(bytes)
        pcm.withUnsafeBytes { wav.append(contentsOf: $0) }
        return wav
    }
}

enum DiveStyle {
    static func register() {
        if let file = Bundle.main.url(forResource: "Bricolage", withExtension: "ttf") {
            CTFontManagerRegisterFontsForURL(file as CFURL, .process, nil)
        }
    }
    static func title(_ size: CGFloat) -> Font {
        .custom("BricolageGrotesque-96ptExtraBold", size: size)
    }
}

extension Color {
    static let diveInk = Color(red: 0.043, green: 0.145, blue: 0.27)
    static let diveSea = Color(red: 0.275, green: 0.678, blue: 0.969)
    static let diveSun = Color(red: 1, green: 0.83, blue: 0.23)
    static let diveLink = Color(red: 0, green: 0.32, blue: 0.62)
}

struct OceanBackdrop: View {
    var paused = false
    private static let surface = Bundle.main.url(forResource: "Ocean", withExtension: "jpg").flatMap(NSImage.init(contentsOf:))
    private static let waves = Bundle.main.url(forResource: "Caustics", withExtension: "png").flatMap(NSImage.init(contentsOf:))

    var body: some View {
        GeometryReader { area in
            let w = area.size.width, h = area.size.height
            ZStack(alignment: .bottom) {
                LinearGradient(colors: [.diveSea, Color(red: 0.54, green: 0.82, blue: 1), .diveSea],
                               startPoint: .bottom, endPoint: .top)
                if let waves = Self.waves {
                    Image(nsImage: waves).resizable().scaledToFill().frame(width: w, height: h)
                        .opacity(0.65).mask(LinearGradient(colors: [.black, .black, .clear], startPoint: .top, endPoint: .bottom))
                }
                if let image = Self.surface {
                    Image(nsImage: image).resizable().scaledToFill().frame(width: w, height: h * 0.43, alignment: .top)
                        .clipped().opacity(0.7)
                        .mask(LinearGradient(colors: [.clear, .black.opacity(0.16), .black], startPoint: .top, endPoint: .bottom))
                    OceanShoal(paused: paused).offset(y: h * 0.395)
                }
            }.frame(width: w, height: h).clipped()
        }.allowsHitTesting(false).accessibilityHidden(true)
    }
}

// Keep the water still and redraw only the band the fish swim through.
private struct OceanShoal: View {
    let paused: Bool
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @Environment(\.controlActiveState) private var activity
    @State private var start = Date()

    var body: some View {
        GeometryReader { area in
            TimelineView(.animation(minimumInterval: activity == .inactive ? 1/15 : 1/60,
                                    paused: paused || reduceMotion)) { tick in
                let elapsed = reduceMotion ? 0 : tick.date.timeIntervalSince(start)
                Canvas { context, _ in
                    context.translateBy(x: 0, y: -area.size.height * 0.15)
                    Self.draw(in: context, size: area.size, time: elapsed)
                }
            }
            .frame(height: area.size.height * 0.5)
            .offset(y: area.size.height * 0.15)
        }
    }

    // Same seeded positions, depth and motion as web/reef.js.
    private struct Fish {
        let x, y, phase: Double
        let depth: Int
    }
    private static let fish: [Fish] = {
        var seed: UInt32 = 2026
        func next() -> Double {
            seed = seed &* 1664525 &+ 1013904223
            return Double(seed) / 4294967296
        }
        return (0..<69).map { Fish(x: next(), y: next(), phase: next(), depth: $0 % 3) }
    }()
    private static let ink: [Color] = [
        Color(red: 0, green: 0.15, blue: 0.22, opacity: 0.31),
        Color(red: 0, green: 0.15, blue: 0.24, opacity: 0.38),
        Color(red: 0, green: 0.12, blue: 0.19, opacity: 0.65)
    ]

    static func draw(in context: GraphicsContext, size: CGSize, time: Double) {
        let unit = min(size.width / 1350, size.height / 900)
        for p in fish {
            let far = p.depth == 0
            let travel = time * (0.015 + 0.002 * Double(p.depth))
            let track = p.x * 0.54 + travel + (far ? 0.59 : -0.07)
            let x = track.truncatingRemainder(dividingBy: 1.35) - 0.05
            guard x > -0.03, x < 1.03 else { continue }
            let drift = 0.035 * sin(6 * x + p.y) + 0.018 * sin(0.63 * time + 5 * p.phase)
            let y = (far ? 0.24 : 0.44) + p.y * 0.094 + drift
            let scale = Double(far ? 4 : 6 + p.depth * 2) * (0.54 + p.phase) * unit
            var layer = context
            layer.translateBy(x: x * size.width, y: y * size.height)
            layer.rotate(by: .radians(0.08 * sin(6 * p.phase + time) + 0.18 * cos(6 * x)))
            layer.scaleBy(x: scale, y: scale)
            let beat = 0.7 + 0.3 * sin(5.5 * time + 19 * p.x)
            layer.fill(silhouette(beat), with: .color(ink[p.depth]))
        }
    }

    private static func silhouette(_ beat: Double) -> Path {
        Path { path in
            let nose = CGPoint(x: 1, y: 0)
            path.move(to: nose)
            path.addCurve(to: .init(x: 0.08, y: -0.28), control1: .init(x: 0.8, y: -0.25),
                          control2: .init(x: 0.25, y: -0.32))
            path.addLine(to: .init(x: -0.19, y: -0.45))
            path.addLine(to: .init(x: -0.16, y: -0.25))
            path.addQuadCurve(to: .init(x: -0.87, y: -0.04), control: .init(x: -0.52, y: -0.17))
            path.addLine(to: .init(x: -0.91 - beat * 0.4, y: -0.31))
            path.addLine(to: .init(x: -0.94 - beat * 0.24, y: 0))
            path.addLine(to: .init(x: -0.97 - beat * 0.36, y: 0.32))
            path.addLine(to: .init(x: -0.86, y: 0.04))
            path.addQuadCurve(to: .init(x: -0.3, y: 0.19), control: .init(x: -0.55, y: 0.14))
            path.addLine(to: .init(x: -0.42, y: 0.27))
            path.addLine(to: .init(x: -0.1, y: 0.22))
            path.addCurve(to: nose, control1: .init(x: 0.5, y: 0.31), control2: .init(x: 0.89, y: 0.16))
        }
    }
}

private struct OceanGlass: ViewModifier {
    @Environment(\.accessibilityReduceTransparency) private var reduceTransparency
    let radius: CGFloat
    let sidebar: Bool

    @ViewBuilder func body(content: Content) -> some View {
        let shape = RoundedRectangle(cornerRadius: radius, style: .continuous)
        content.background {
            shape.fill(Color.white.opacity(reduceTransparency ? 1 : sidebar ? 0.92 : 0.97))
                .shadow(color: Color.diveInk.opacity(0.13), radius: 14, y: 7)
        }
    }
}

extension View {
    func oceanGlass(_ radius: CGFloat = 22, sidebar: Bool = false) -> some View {
        modifier(OceanGlass(radius: radius, sidebar: sidebar))
            .overlay(RoundedRectangle(cornerRadius: radius, style: .continuous)
                .strokeBorder(.white.opacity(0.18), lineWidth: 0.8).allowsHitTesting(false))
    }
}
