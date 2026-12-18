import SwiftUI

struct LiveReview: View {
    let request: LiveSession.Review

    var body: some View {
        VStack(alignment: .leading, spacing: 12) {
            Text(request.title).font(.headline)
            ScrollView {
                VStack(alignment: .leading, spacing: 12) {
                    if let preview = request.preview {
                        Image(nsImage: preview.image)
                            .resizable().scaledToFit()
                            .overlay { ActionMarkers(points: preview.points) }
                            .frame(maxHeight: 360)
                            .accessibilityLabel("Screen snapshot. Targets are listed below.")
                            .privacySensitive()
                    }
                    Text(verbatim: request.detail)
                        .monospaced().fixedSize(horizontal: false, vertical: true)
                }
                .frame(maxWidth: .infinity, alignment: .leading)
            }
            .id(request.id)
            HStack {
                Button("Decline") { LiveSession.shared.decide(request.id, allow: false) }
                Spacer()
                if let expires = request.preview?.expires {
                    TimelineView(.periodic(from: .now, by: 0.25)) { _ in
                        let remaining = ContinuousClock.now.duration(to: expires)
                        HStack {
                            Text("\(max(0, remaining.components.seconds + 1))s left")
                                .foregroundStyle(.secondary).monospacedDigit()
                            Button(request.approve) { LiveSession.shared.decide(request.id, allow: true) }
                                .buttonStyle(.borderedProminent)
                                .disabled(remaining <= .zero)
                        }
                    }
                } else {
                    Button(request.approve) { LiveSession.shared.decide(request.id, allow: true) }
                        .buttonStyle(.borderedProminent)
                }
            }
        }
        .padding(18)
        .background(.regularMaterial, in: RoundedRectangle(cornerRadius: 22))
        .overlay(RoundedRectangle(cornerRadius: 22).strokeBorder(.primary.opacity(0.13)))
    }
}

// Keep the dot on the true target. Offset and separate the badges so that
// actions at the same coordinate can all be identified.
private struct ActionMarkers: View {
    let points: [CGPoint?]

    var body: some View {
        Canvas { context, size in
            var badges: [CGPoint] = []
            for (index, point) in points.enumerated() {
                guard let point else { continue }
                let target = CGPoint(x: point.x * size.width, y: point.y * size.height)
                let badge = position(for: target, in: size, avoiding: badges)
                badges.append(badge)
                var line = Path()
                line.move(to: target)
                line.addLine(to: badge)
                context.stroke(line, with: .color(.black), lineWidth: 3)
                context.stroke(line, with: .color(.yellow), lineWidth: 1.5)
                for (center, radius) in [(target, CGFloat(3)), (badge, CGFloat(10))] {
                    let circle = Path(ellipseIn: CGRect(x: center.x - radius, y: center.y - radius,
                                                       width: 2 * radius, height: 2 * radius))
                    context.fill(circle, with: .color(.yellow))
                    context.stroke(circle, with: .color(.black), lineWidth: 1.5)
                }
                let number = Text(String(index + 1)).font(.system(size: 12, weight: .bold)).foregroundColor(.black)
                context.draw(number, at: badge)
            }
        }
        .accessibilityHidden(true)
    }

    private func position(for target: CGPoint, in size: CGSize, avoiding others: [CGPoint]) -> CGPoint {
        for radius in [CGFloat(24), 48, 72, 96] {
            for step in 0..<12 {
                let angle = CGFloat(step) * .pi / 6
                let x = min(size.width - 11, max(11, target.x + radius * cos(angle)))
                let y = min(size.height - 11, max(11, target.y - radius * sin(angle)))
                if hypot(x - target.x, y - target.y) > 15,
                   others.allSatisfy({ hypot(x - $0.x, y - $0.y) >= 23 }) {
                    return CGPoint(x: x, y: y)
                }
            }
        }
        return target
    }
}
