import SwiftUI

// In-memory only. Keep the two speakers separate even when transcript
// fragments arrive interleaved during an interruption.
struct LiveTranscript {
    struct Turn: Identifiable {
        let id = UUID()
        let user: Bool
        var text: String
        var end: Int?
    }

    private(set) var turns: [Turn] = []
    private var recentIDs: [String] = []

    mutating func append(user: Bool, text: String, id: String?, start: Int?, end: Int?) {
        guard !text.isEmpty, text.utf8.count <= 8192 else { return }
        if let id, !id.isEmpty {
            guard id.utf8.count <= 256, !recentIDs.contains(id) else { return }
            if recentIDs.count == 128 { recentIDs.removeFirst() }
            recentIDs.append(id)
        }
        if let i = turns.lastIndex(where: { $0.user == user }) {
            let continues: Bool
            if let start, let last = turns[i].end, last >= 0, last <= Int.max - 1500 {
                continues = (last...(last + 1500)).contains(start)
            } else {
                continues = i == turns.count - 1
            }
            if continues && turns[i].text.utf8.count + text.utf8.count <= 8192 {
                turns[i].text += text
                turns[i].end = end
                return
            }
        }
        if turns.count == 24 { turns.removeFirst() }
        turns.append(Turn(user: user, text: text, end: end))
    }
}

// A display-only mirror of the document accepted by the Mac. The drawing
// vocabulary has no markup, file paths, external resources or action targets.
struct PhoneCanvas: Decodable {
    enum Style: String, Decodable { case numbered, checklist }
    enum Kind: String, Decodable { case box, oval, line, arrow, label }
    enum Ink: String, Decodable {
        case ink, teal, blue, amber, rose

        var color: Color {
            switch self {
            case .ink: return Color(red: 0.03, green: 0.12, blue: 0.17)
            case .teal: return Color(red: 0, green: 0.42, blue: 0.4)
            case .blue: return Color(red: 0.07, green: 0.32, blue: 0.73)
            case .amber: return Color(red: 0.61, green: 0.32, blue: 0)
            case .rose: return Color(red: 0.74, green: 0.11, blue: 0.27)
            }
        }
    }

    struct Mark: Decodable {
        let kind: Kind
        let color: Ink
        let x, y, x2, y2: Int
        let label: String

        var valid: Bool {
            guard (0...100).contains(x), (0...100).contains(x2),
                  (0...60).contains(y), (0...60).contains(y2), label.utf8.count <= 96 else { return false }
            switch kind {
            case .line, .arrow: return label.isEmpty && (x != x2 || y != y2)
            case .box, .oval, .label: return x < x2 && y < y2 && (kind != .label || !label.isEmpty)
            }
        }
    }

    let title: String
    let text: String
    let style: Style
    let items: [String]
    let drawing: [Mark]

    var valid: Bool {
        (1...180).contains(title.utf8.count) && text.utf8.count <= 8192 &&
        items.count <= 24 && items.allSatisfy { (1...640).contains($0.utf8.count) } &&
        drawing.count <= 24 && drawing.allSatisfy(\.valid) &&
        (!text.isEmpty || !items.isEmpty || !drawing.isEmpty)
    }
}

struct TranscriptCard: View {
    let transcript: LiveTranscript
    @State private var expanded = false

    var body: some View {
        VStack(alignment: .leading, spacing: 10) {
            Button {
                expanded.toggle()
            } label: {
                HStack {
                    Label("Transcript", systemImage: "captions.bubble")
                    Spacer()
                    Text(expanded ? "Latest" : "Expand")
                    Image(systemName: expanded ? "chevron.up" : "chevron.down")
                }
                .font(.subheadline.weight(.semibold)).frame(minHeight: 44)
                .contentShape(Rectangle())
            }
            .accessibilityValue(expanded ? "Expanded" : "Latest turns")
            ForEach(transcript.turns.suffix(expanded ? 24 : 2)) { turn in
                VStack(alignment: .leading, spacing: 3) {
                    Text(turn.user ? "You" : "Scubadive")
                        .font(.caption.weight(.medium)).foregroundStyle(.white.opacity(0.75))
                    Text(verbatim: turn.text)
                        .lineLimit(expanded ? nil : 3).truncationMode(.head)
                        .fixedSize(horizontal: false, vertical: true)
                        .textSelection(.enabled)
                }
                .accessibilityElement(children: .combine)
            }
        }
        .padding(.horizontal, 16).padding(.bottom, 16).padding(.top, 4)
        .background(.black.opacity(0.22), in: RoundedRectangle(cornerRadius: 19))
        .privacySensitive()
    }
}

struct PhoneCanvasCard: View {
    let page: PhoneCanvas

    var body: some View {
        VStack(alignment: .leading, spacing: 12) {
            Label("Canvas", systemImage: "pencil.and.outline")
                .font(.subheadline.weight(.semibold)).foregroundStyle(PhoneCanvas.Ink.teal.color)
            Text(verbatim: page.title).font(.title3.bold()).accessibilityAddTraits(.isHeader)
            if !page.drawing.isEmpty {
                diagram.aspectRatio(100.0 / 60, contentMode: .fit)
            }
            if !page.text.isEmpty {
                Text(verbatim: page.text).lineSpacing(3)
            }
            ForEach(page.items.indices, id: \.self) { i in
                HStack(alignment: .firstTextBaseline, spacing: 8) {
                    if page.style == .numbered {
                        Text("\(i + 1).").monospacedDigit().fontWeight(.semibold)
                    } else {
                        Image(systemName: "circle").font(.caption).accessibilityHidden(true)
                    }
                    Text(verbatim: page.items[i])
                }.accessibilityElement(children: .combine)
            }
        }
        .textSelection(.enabled)
        .foregroundStyle(PhoneCanvas.Ink.ink.color)
        .frame(maxWidth: .infinity, alignment: .leading)
        .padding(18)
        .background(.white, in: RoundedRectangle(cornerRadius: 19))
        .privacySensitive()
    }

    private var diagram: some View {
        Canvas { context, size in
            let scale = min(size.width / 100, size.height / 60)
            for item in page.drawing {
                let a = CGPoint(x: CGFloat(item.x) * scale, y: CGFloat(item.y) * scale)
                let b = CGPoint(x: CGFloat(item.x2) * scale, y: CGFloat(item.y2) * scale)
                let ink = item.color.color
                switch item.kind {
                case .line, .arrow:
                    var line = Path()
                    line.move(to: a)
                    line.addLine(to: b)
                    if item.kind == .arrow {
                        let angle = atan2(b.y - a.y, b.x - a.x)
                        let length = min(scale * 3, hypot(b.x - a.x, b.y - a.y) / 2)
                        for offset: CGFloat in [-0.5, 0.5] {
                            line.move(to: b)
                            line.addLine(to: CGPoint(x: b.x - length * cos(angle + offset),
                                                      y: b.y - length * sin(angle + offset)))
                        }
                    }
                    context.stroke(line, with: .color(ink), style: StrokeStyle(lineWidth: 1.6, lineCap: .round))
                case .box, .oval, .label:
                    let bounds = CGRect(x: a.x, y: a.y, width: b.x - a.x, height: b.y - a.y)
                    if item.kind != .label {
                        let shape = item.kind == .box ? Path(roundedRect: bounds, cornerRadius: 6) : Path(ellipseIn: bounds)
                        context.fill(shape, with: .color(ink.opacity(0.09)))
                        context.stroke(shape, with: .color(ink), lineWidth: 1.4)
                    }
                    if !item.label.isEmpty {
                        let label = Text(verbatim: item.label)
                            .font(.system(size: min(16, 4 * scale), weight: .semibold, design: .rounded))
                            .foregroundColor(ink)
                        let resolved = context.resolve(label)
                        let natural = resolved.measure(in: CGSize(width: 4096, height: 100))
                        let fit = min(1, bounds.width / max(1, natural.width), bounds.height / max(1, natural.height))
                        var layer = context
                        layer.translateBy(x: bounds.midX, y: bounds.midY)
                        layer.scaleBy(x: fit, y: fit)
                        layer.draw(resolved, at: .zero)
                    }
                }
            }
        }
        .accessibilityLabel("Canvas drawing")
        .accessibilityValue(Text(verbatim: page.drawing.map(\.label).filter { !$0.isEmpty }.joined(separator: ", ")))
    }
}
