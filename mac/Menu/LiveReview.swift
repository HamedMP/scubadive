import SwiftUI

struct LiveReview: View {
    let request: LiveSession.Review

    private static let mint = Color(red: 0.39, green: 0.94, blue: 0.85)
    private static let ink = Color(red: 0.03, green: 0.12, blue: 0.17)

    // Measure the actual wrapped content once per request. A long draft or a
    // short display scrolls inside the card while the decisions stay in reach.
    @MainActor func size(in visible: CGSize) -> CGSize {
        let width = min(424, visible.width - 24)
        let limit = max(180, min(440, visible.height - 190))
        let height = NSHostingController(rootView: self)
            .sizeThatFits(in: CGSize(width: width, height: limit)).height
        return CGSize(width: width, height: min(limit, ceil(height)))
    }

    private var details: some View {
        VStack(alignment: .leading, spacing: 8) {
            Text(verbatim: request.title)
                .font(.system(size: 15, weight: .semibold))
                .accessibilityAddTraits(.isHeader)
            if let preview = request.preview {
                Image(nsImage: preview.image)
                    .resizable().scaledToFit()
                    .overlay { ActionMarkers(points: preview.points) }
                    .frame(maxWidth: .infinity, maxHeight: 260)
                    .accessibilityLabel("Screen snapshot. Targets are listed below.")
            }
            Text(verbatim: request.detail)
                .font(.system(size: 13))
                .foregroundStyle(.white.opacity(0.84))
                .lineSpacing(2)
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        .fixedSize(horizontal: false, vertical: true)
        .privacySensitive()
    }

    private func decisions(expires: ContinuousClock.Instant?) -> some View {
        let remaining = expires.map { ContinuousClock.now.duration(to: $0) }
        let expired = remaining.map { $0 <= .zero } ?? false
        return HStack(spacing: 8) {
            if let remaining {
                Text(expired ? "Expired" : "\(remaining.components.seconds + 1)s left")
                    .font(.callout.monospacedDigit())
                    .foregroundStyle(.white.opacity(0.75))
            }
            Spacer(minLength: 0)
            Button { LiveSession.shared.decide(request.id, allow: false) } label: {
                Text("Decline").padding(.horizontal, 16).frame(height: 32)
                    .background(.white.opacity(0.12), in: Capsule())
            }
            Button { LiveSession.shared.decide(request.id, allow: true) } label: {
                Text(verbatim: request.approve).padding(.horizontal, 16).frame(height: 32)
                    .foregroundStyle(Self.ink)
                    .background(Self.mint, in: Capsule())
            }
            .disabled(expired)
            .opacity(expired ? 0.5 : 1)
        }
        .font(.system(size: 13, weight: .semibold))
        .buttonStyle(.plain)
    }

    var body: some View {
        let shape = RoundedRectangle(cornerRadius: 19, style: .continuous)
        VStack(spacing: 12) {
            ViewThatFits(in: .vertical) {
                details
                ScrollView { details }
            }
            if let expires = request.preview?.expires {
                TimelineView(.periodic(from: .now, by: 0.25)) { _ in
                    decisions(expires: expires)
                }
            } else {
                decisions(expires: nil)
            }
        }
        .padding(16)
        .foregroundStyle(.white)
        .background(Self.ink.opacity(0.84), in: shape)
        .background(.ultraThinMaterial, in: shape)
        .overlay(shape.strokeBorder(.white.opacity(0.24)))
        .environment(\.colorScheme, .dark)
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
