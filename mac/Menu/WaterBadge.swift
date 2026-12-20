import AppKit
import SwiftUI

/// The Dock artwork without its square background.
struct DiveMark: View {
    private static let pearl = Bundle.main.url(forResource: "Pearl", withExtension: "png")
        .flatMap { NSImage(contentsOf: $0) }
    var width: CGFloat = 23

    var body: some View {
        Image(nsImage: Self.pearl ?? NSApp.applicationIconImage)
            .resizable().interpolation(.high).scaledToFit()
            .frame(width: width, height: width)
            .shadow(color: .diveInk.opacity(0.42), radius: width * 0.045, y: width * 0.03)
            .accessibilityHidden(true)
    }
}

/// A suspended droplet has no up direction. Superimpose two small surface
/// oscillations on a sphere, with a continuous tangent all the way around.
private struct DropOutline: Shape {
    let angle: Double
    let amplitude: Double

    func path(in rect: CGRect) -> Path {
        let radius = min(rect.width, rect.height) * 0.455
        let count = 36
        func sample(_ i: Int) -> CGPoint {
            let t = Double(i % count) * 2 * .pi / Double(count) - .pi / 2
            let wave = cos(2 * t - angle) + 0.4 * sin(3 * t + 2 * angle)
            let r = radius * (1 + amplitude * wave)
            return CGPoint(x: rect.midX + r * cos(t), y: rect.midY + r * sin(t))
        }
        func midpoint(_ a: CGPoint, _ b: CGPoint) -> CGPoint {
            CGPoint(x: (a.x + b.x) / 2, y: (a.y + b.y) / 2)
        }
        var p = Path()
        var control = sample(0)
        p.move(to: midpoint(sample(count - 1), control))
        for i in 1...count {
            let next = sample(i)
            p.addQuadCurve(to: midpoint(control, next), control: control)
            control = next
        }
        p.closeSubpath()
        return p
    }
}

private struct Current: Shape {
    let angle: Double
    func path(in rect: CGRect) -> Path {
        var p = Path()
        let w = rect.width, h = rect.height
        // A travelling wave. Match the tangent on either side of the midpoint.
        let a = sin(angle) * h * 0.115
        let b = cos(angle) * h * 0.14
        let y = h * 0.66
        p.move(to: CGPoint(x: 0, y: y + a))
        p.addCurve(to: CGPoint(x: w * 0.5, y: y - a),
                   control1: CGPoint(x: w / 6, y: y + a + b),
                   control2: CGPoint(x: w / 3, y: y - a + b))
        p.addCurve(to: CGPoint(x: w, y: y + a),
                   control1: CGPoint(x: w * 2 / 3, y: y - a - b),
                   control2: CGPoint(x: w * 5 / 6, y: y + a - b))
        p.addLine(to: CGPoint(x: w, y: h))
        p.addLine(to: CGPoint(x: 0, y: h))
        p.closeSubpath()
        return p
    }
}

struct WaterBadge: View {
    let phase: Double
    let pop: Double
    let active: Bool

    var body: some View {
        let angle = phase * 2 * .pi
        let amplitude = (active ? 0.051 : 0.022) + 0.014 * (1 - pop)
        let drop = DropOutline(angle: angle, amplitude: amplitude)
        ZStack {
            drop.fill(LinearGradient(colors: [Color(red: 0.88, green: 0.99, blue: 1), .diveSea, .diveLink, .diveInk],
                                     startPoint: .topLeading, endPoint: .bottomTrailing))
            ZStack {
                Current(angle: angle * 2).fill(.white.opacity(0.25))
                Current(angle: angle * 2 + 2.4).fill(Color.diveLink.opacity(0.68))
                drop.stroke(.white.opacity(0.92), lineWidth: 2.6)
            }.clipShape(drop)
            drop.stroke(Color.diveInk.opacity(0.55), lineWidth: 0.7)
            drop.trim(from: 0.812, to: 0.917)
                .stroke(.white.opacity(0.95), style: StrokeStyle(lineWidth: 2.2, lineCap: .round))
                .scaleEffect(0.83)
            drop.trim(from: 0.328, to: 0.432)
                .stroke(Color.cyan.opacity(0.9), style: StrokeStyle(lineWidth: 1.5, lineCap: .round))
                .scaleEffect(0.9)
            DiveMark(width: 33)
                .offset(x: -0.8 + sin(angle) * 0.6, y: sin(angle + 0.6) * 0.75)
        }
        .frame(width: 54, height: 54)
        .shadow(color: .diveInk.opacity(0.24), radius: 3, y: 2)
        .offset(y: -5 * (1 - pop) + sin(angle) * 1.5)
        .accessibilityHidden(true)
    }
}

/// Keep time local to the artwork. Changing state never moves the button's hit area.
struct FloatingDrop: View {
    var active = false
    var muted = false
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @State private var entered = Date.now

    var body: some View {
        let still = reduceMotion || (muted && !active)
        TimelineView(.animation(minimumInterval: 1.0 / 30, paused: still)) { time in
            let age = max(0, time.date.timeIntervalSince(entered))
            WaterBadge(phase: still ? 0 : age / 3.6,
                       pop: still ? 1 : min(1, age / 0.34), active: active && !still)
                .saturation(muted && !active ? 0.5 : 1)
        }
        .frame(width: 54, height: 60)
    }
}

/// A low waterline animates only during work. The controls above it stay fixed.
struct TideCapsule: View {
    var busy: Bool
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    var body: some View {
        ZStack(alignment: .bottom) {
            LinearGradient(colors: [Color.diveInk, Color(red: 0.025, green: 0.08, blue: 0.19)],
                           startPoint: .top, endPoint: .bottom)
            if busy {
                TimelineView(.animation(minimumInterval: 1.0 / 30, paused: reduceMotion)) { time in
                    let angle = reduceMotion ? 0 : time.date.timeIntervalSinceReferenceDate * 3.2
                    Current(angle: angle).fill(Color.diveSea.opacity(0.44))
                        .overlay(Current(angle: angle + 1.75).fill(Color.cyan.opacity(0.29)))
                }
                .frame(height: 15)
                .transition(.opacity)
            }
        }
        .clipShape(Capsule())
        .overlay(Capsule().strokeBorder(.white.opacity(0.24), lineWidth: 0.8))
        .animation(reduceMotion ? nil : .easeOut(duration: 0.19), value: busy)
        .allowsHitTesting(false)
    }
}
