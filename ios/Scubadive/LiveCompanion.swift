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
    private var delegationID: String?
    private var recentDelegations: [String] = []
    private var provisionalReply: Turn?
    private var hasSpokenReply = false

    // A delegated answer can precede a spoken transcript or be the only
    // answer. Only show it in Talk & read, until the first spoken delta.
    func visibleTurns(repliesOnly: Bool) -> [Turn] {
        guard repliesOnly else { return turns }
        var replies = turns.filter { !$0.user }
        if let provisionalReply { replies.append(provisionalReply) }
        return replies
    }

    mutating func beginDelegation(_ id: String?) {
        guard let id, (1...256).contains(id.utf8.count), !recentDelegations.contains(id) else { return }
        if recentDelegations.count == 128 { recentDelegations.removeFirst() }
        recentDelegations.append(id)
        delegationID = id
        provisionalReply = nil
    }

    mutating func acceptReply(_ text: String, delegation: String?) {
        guard let delegation, delegation == delegationID, !hasSpokenReply else { return }
        provisionalReply = Turn(user: false, text: text)
    }

    mutating func cancelDelegation(_ id: String?) -> Bool {
        guard id == nil || id == delegationID else { return false }
        delegationID = nil
        provisionalReply = nil
        return true
    }

    mutating func append(user: Bool, text: String, id: String?, start: Int?, end: Int?) {
        guard !text.isEmpty, text.utf8.count <= 8192 else { return }
        if let id, !id.isEmpty {
            guard id.utf8.count <= 256, !recentIDs.contains(id) else { return }
            if recentIDs.count == 128 { recentIDs.removeFirst() }
            recentIDs.append(id)
        }
        // An interruption retires the previous answer. Late events for the
        // old delegation must not replace the new request's reply.
        if user { delegationID = nil }
        hasSpokenReply = !user
        provisionalReply = nil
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
    enum Kind: String, Decodable { case box, oval, line, arrow, label, path }

    struct Mark: Decodable {
        let kind: Kind
        let color, fill: CanvasPaint
        let width: CGFloat
        let vector: CanvasPath?
        let x, y, x2, y2: Int
        let label: String

        private enum CodingKeys: String, CodingKey { case kind, color, fill, width, d, x, y, x2, y2, label }

        init(from decoder: Decoder) throws {
            let fields = try decoder.container(keyedBy: CodingKeys.self)
            kind = try fields.decode(Kind.self, forKey: .kind)
            color = try fields.decode(CanvasPaint.self, forKey: .color)
            fill = try fields.decodeIfPresent(CanvasPaint.self, forKey: .fill) ?? .none
            width = try fields.decodeIfPresent(CGFloat.self, forKey: .width) ?? 0.55
            x = try fields.decode(Int.self, forKey: .x)
            y = try fields.decode(Int.self, forKey: .y)
            x2 = try fields.decode(Int.self, forKey: .x2)
            y2 = try fields.decode(Int.self, forKey: .y2)
            label = try fields.decode(String.self, forKey: .label)
            let d = try fields.decodeIfPresent(String.self, forKey: .d) ?? ""
            if kind == .path {
                guard let path = CanvasPath(d) else { throw URLError(.badServerResponse) }
                vector = path
            } else {
                guard d.isEmpty else { throw URLError(.badServerResponse) }
                vector = nil
            }
        }

        var valid: Bool {
            guard (0...100).contains(x), (0...100).contains(x2),
                  (0...60).contains(y), (0...60).contains(y2), label.utf8.count <= 96,
                  (0...10).contains(width) else { return false }
            switch kind {
            case .path: return label.isEmpty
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
        drawing.count <= 96 && drawing.allSatisfy(\.valid) &&
        (!text.isEmpty || !items.isEmpty || !drawing.isEmpty)
    }
}

struct TranscriptCard: View {
    let transcript: LiveTranscript
    var repliesOnly = false
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @State private var expanded = false

    var body: some View {
        VStack(alignment: .leading, spacing: 10) {
            Button {
                withAnimation(reduceMotion ? nil : .smooth(duration: 0.2)) { expanded.toggle() }
            } label: {
                HStack {
                    Label(repliesOnly ? "Replies" : "Transcript", systemImage: "captions.bubble")
                    Spacer()
                    Text(expanded ? "Latest" : "Expand")
                    Image(systemName: "chevron.down").rotationEffect(.degrees(expanded ? 180 : 0))
                }
                .font(.subheadline.weight(.semibold)).frame(minHeight: 44)
                .contentShape(Rectangle())
            }
            .accessibilityValue(expanded ? "Expanded" : "Latest turns")
            let visible = transcript.visibleTurns(repliesOnly: repliesOnly)
            ForEach(visible.suffix(expanded ? 24 : (repliesOnly ? 1 : 2))) { turn in
                VStack(alignment: .leading, spacing: 3) {
                    if !repliesOnly {
                        Text(turn.user ? "You" : "Scubadive")
                            .font(.caption.weight(.medium)).foregroundStyle(deep.opacity(0.75))
                    }
                    Text(verbatim: turn.text)
                        .lineLimit(expanded ? nil : (repliesOnly ? 6 : 3)).truncationMode(.head)
                        .fixedSize(horizontal: false, vertical: true)
                        .textSelection(.enabled)
                }
                .accessibilityElement(children: .combine)
            }
        }
        .padding(.horizontal, 16).padding(.bottom, 16).padding(.top, 4)
        .foregroundStyle(deep)
        .background(.white, in: RoundedRectangle(cornerRadius: 19))
        .privacySensitive()
    }
}

struct PhoneCanvasCard: View {
    let page: PhoneCanvas
    @State private var collapsed = false

    var body: some View {
        VStack(alignment: .leading, spacing: 6) {
            Button { collapsed.toggle() } label: {
                HStack {
                    Label(collapsed ? "Show Canvas" : "Canvas", systemImage: "pencil.and.outline")
                    Spacer()
                    Image(systemName: collapsed ? "chevron.down" : "xmark")
                }
                .font(.subheadline.weight(.semibold)).foregroundStyle(CanvasPaint.teal.color)
                .frame(minHeight: 44).contentShape(Rectangle())
            }
            .accessibilityLabel(collapsed ? "Show Canvas" : "Hide Canvas")
            if !collapsed { content.padding(.bottom, 12) }
        }
        .foregroundStyle(CanvasPaint.ink.color)
        .frame(maxWidth: .infinity, alignment: .leading)
        .padding(.horizontal, 18).padding(.vertical, 6)
        .background(.white, in: RoundedRectangle(cornerRadius: 19))
        .privacySensitive()
    }

    private var content: some View {
        VStack(alignment: .leading, spacing: 12) {
            Text(verbatim: page.title).font(.title3.bold()).accessibilityAddTraits(.isHeader)
            if !page.drawing.isEmpty {
                diagram.aspectRatio(104.0 / 64, contentMode: .fit)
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
    }

    private var diagram: some View {
        Canvas { context, size in
            let scale = min(size.width / 104, size.height / 64)
            guard scale > 0 else { return }
            context.translateBy(x: (size.width - 100 * scale) / 2, y: (size.height - 60 * scale) / 2)
            context.clip(to: Path(CGRect(x: -2 * scale, y: -2 * scale, width: 104 * scale, height: 64 * scale)))
            for item in page.drawing {
                let a = CGPoint(x: CGFloat(item.x) * scale, y: CGFloat(item.y) * scale)
                let b = CGPoint(x: CGFloat(item.x2) * scale, y: CGFloat(item.y2) * scale)
                let ink = item.color.color
                let style = StrokeStyle(lineWidth: item.width * scale, lineCap: .round, lineJoin: .round)
                switch item.kind {
                case .path:
                    guard let path = item.vector?.path.applying(CGAffineTransform(scaleX: scale, y: scale)) else { continue }
                    context.fill(path, with: .color(item.fill.color))
                    if item.width > 0 { context.stroke(path, with: .color(ink), style: style) }
                case .line, .arrow:
                    guard item.width > 0 else { continue }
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
                    context.stroke(line, with: .color(ink), style: style)
                case .box, .oval, .label:
                    let bounds = CGRect(x: a.x, y: a.y, width: b.x - a.x, height: b.y - a.y)
                    let shape = item.kind == .oval ? Path(ellipseIn: bounds) : Path(roundedRect: bounds, cornerRadius: 2 * scale)
                    let fill = item.kind == .label && item.fill == .none ? Color.white : item.fill.color
                    context.fill(shape, with: .color(fill))
                    if item.kind != .label && item.width > 0 {
                        context.stroke(shape, with: .color(ink), style: style)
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
