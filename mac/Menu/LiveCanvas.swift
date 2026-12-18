import AppKit
import Foundation
import SwiftUI

// A complete replacement document. No markup, remote assets or executable
// drawing commands. Empty strings and arrays omit unused sections.
struct LiveCanvas: Hashable, Sendable {
    enum Style: String, Sendable { case numbered, checklist }
    enum Kind: String, CaseIterable, Sendable { case box, oval, line, arrow, label }
    enum Ink: String, CaseIterable, Sendable { case ink, teal, blue, amber, rose }
    struct Mark: Hashable, Sendable {
        let kind: Kind
        let color: Ink
        let x, y, x2, y2: Int
        let label: String
    }

    let title: String
    let text: String
    let style: Style
    let items: [String]
    let drawing: [Mark]

    private enum Invalid: Error { case document }
    private typealias JSON = [String: Any]
    private static let fields = ["title", "text", "style", "items", "drawing"]
    private static let markFields = ["kind", "color", "x", "y", "x2", "y2", "label"]

    static var tool: [String: Any] {
        let x: JSON = ["type": "integer", "minimum": 0, "maximum": 100]
        let y: JSON = ["type": "integer", "minimum": 0, "maximum": 60]
        let string: JSON = ["type": "string"]
        let mark: JSON = [
            "type": "object", "additionalProperties": false, "required": markFields,
            "properties": [
                "kind": ["type": "string", "enum": Kind.allCases.map(\.rawValue)],
                "color": ["type": "string", "enum": Ink.allCases.map(\.rawValue)],
                "x": x, "y": y, "x2": x, "y2": y,
                "label": string
            ] as JSON
        ]
        let properties: JSON = [
            "title": string, "text": string,
            "style": ["type": "string", "enum": ["numbered", "checklist"]],
            "items": ["type": "array", "items": string, "maxItems": 24] as JSON,
            "drawing": ["type": "array", "items": mark, "maxItems": 24] as JSON
        ]
        return [
            "type": "function", "name": "update_canvas", "strict": true,
            "description": """
            Replace the Mac canvas with a short title and plain writing, list, sketch or combination. \
            Use "" or [] for unused sections. At least one section must have content. \
            Draw on a 100 × 60 grid from top left. x,y and x2,y2 are endpoints for lines/arrows \
            (empty label), or upper left and lower right corners for boxes, ovals and standalone \
            labels. Use short labels and leave room for arrows. Keep the whole call under 1800 tokens.
            """,
            "parameters": ["type": "object", "properties": properties, "required": fields,
                           "additionalProperties": false] as JSON
        ]
    }

    private static func clean(_ value: String, limit: Int, multiline: Bool = false) throws -> String {
        guard value.utf8.count <= limit, !value.unicodeScalars.contains(where: { scalar in
            if multiline && (scalar.value == 10 || scalar.value == 9) { return false }
            switch scalar.value {
            case 0...31, 127...159, 0x2028...0x202E, 0x2066...0x2069: return true
            default: return false
            }
        }) else { throw Invalid.document }
        return value.trimmingCharacters(in: .whitespacesAndNewlines)
    }

    private static func parseMark(_ raw: JSON) throws -> Mark {
        func coordinate(_ field: String, _ maximum: Int) throws -> Int {
            guard let number = raw[field] as? NSNumber, CFGetTypeID(number) != CFBooleanGetTypeID(),
                  let value = number as? Int, (0...maximum).contains(value) else { throw Invalid.document }
            return value
        }
        guard Set(raw.keys) == Set(markFields),
              let kind = Kind(rawValue: raw["kind"] as? String ?? ""),
              let color = Ink(rawValue: raw["color"] as? String ?? ""),
              let caption = raw["label"] as? String else { throw Invalid.document }
        let label = try clean(caption, limit: 96)
        let x = try coordinate("x", 100), y = try coordinate("y", 60)
        let x2 = try coordinate("x2", 100), y2 = try coordinate("y2", 60)
        switch kind {
        case .line, .arrow:
            guard label.isEmpty, x != x2 || y != y2 else { throw Invalid.document }
        case .box, .oval, .label:
            guard x < x2, y < y2, kind != .label || !label.isEmpty else { throw Invalid.document }
        }
        return Mark(kind: kind, color: color, x: x, y: y, x2: x2, y2: y2, label: label)
    }

    static func parse(_ args: String) throws -> LiveCanvas {
        guard args.utf8.count <= 16_384,
              let raw = try JSONSerialization.jsonObject(with: Data(args.utf8)) as? JSON,
              Set(raw.keys) == Set(fields), let heading = raw["title"] as? String,
              let prose = raw["text"] as? String,
              let style = Style(rawValue: raw["style"] as? String ?? ""),
              let items = raw["items"] as? [String], items.count <= 24,
              let marks = raw["drawing"] as? [JSON], marks.count <= 24 else { throw Invalid.document }
        let title = try clean(heading, limit: 180)
        let text = try clean(prose, limit: 8192, multiline: true)
        let rows = try items.map { try clean($0, limit: 640) }
        guard !title.isEmpty, !rows.contains(""),
              !text.isEmpty || !rows.isEmpty || !marks.isEmpty else { throw Invalid.document }
        return LiveCanvas(title: title, text: text, style: style, items: rows,
                          drawing: try marks.map(parseMark))
    }

    static var example: LiveCanvas {
        LiveCanvas(title: "Saturday at the market", text: "", style: .checklist,
                   items: ["A loaf of sourdough", "Ripe peaches", "A bunch of mint",
                           "Fresh ricotta", "Flowers for the kitchen"], drawing: [])
    }

    static var diagramExample: LiveCanvas {
        LiveCanvas(
            title: "Where the rain goes",
            text: "The sun lifts water from the sea. Gravity brings it home.",
            style: .numbered,
            items: [
                "Water evaporates from the ocean and rises as vapor.",
                "The vapor cools into tiny droplets that form clouds.",
                "Rain falls on land and streams carry water back to the sea."
            ],
            drawing: [
                Mark(kind: .oval, color: .blue, x: 35, y: 3, x2: 65, y2: 19, label: "Clouds"),
                Mark(kind: .box, color: .teal, x: 4, y: 38, x2: 32, y2: 52, label: "Ocean"),
                Mark(kind: .box, color: .amber, x: 68, y: 38, x2: 96, y2: 52, label: "Land"),
                Mark(kind: .arrow, color: .teal, x: 19, y: 34, x2: 34, y2: 17, label: ""),
                Mark(kind: .arrow, color: .blue, x: 66, y: 17, x2: 81, y2: 34, label: ""),
                Mark(kind: .arrow, color: .amber, x: 64, y: 45, x2: 36, y2: 45, label: ""),
                Mark(kind: .label, color: .teal, x: 0, y: 13, x2: 27, y2: 21, label: "Evaporation"),
                Mark(kind: .label, color: .blue, x: 75, y: 13, x2: 98, y2: 21, label: "Rain"),
                Mark(kind: .label, color: .ink, x: 37, y: 47, x2: 63, y2: 55, label: "Runoff")
            ]
        )
    }

    static func selfTest() throws {
        func encode(_ json: JSON) throws -> String {
            String(decoding: try JSONSerialization.data(withJSONObject: json), as: UTF8.self)
        }
        let mark: JSON = ["kind": "arrow", "color": "teal", "x": 100, "y": 60,
                          "x2": 1, "y2": 0, "label": ""]
        let doc: JSON = ["title": "Plan", "text": "Draft\nOne", "style": "checklist",
                         "items": ["Check"], "drawing": [mark]]
        let canvas = try parse(encode(doc))
        guard JSONSerialization.isValidJSONObject(tool), canvas.drawing.first?.x == 100,
              canvas.style == .checklist, canvas.items == ["Check"] else { throw Invalid.document }
        var invalid: [JSON] = [
            ["title": "  "], ["style": "html"], ["script": true], ["text": "a\0b"],
            ["items": Array(repeating: "x", count: 25)], ["drawing": [], "text": "", "items": []]
        ]
        for change: JSON in [["x": true], ["x": 0.1], ["y": 61], ["x2": -1], ["kind": "path"],
                             ["color": "custom"], ["url": "invalid"], ["x2": 100, "y2": 60]] {
            invalid.append(["drawing": [mark.merging(change) { _, value in value }]])
        }
        for change in invalid {
            let input = try encode(doc.merging(change) { _, value in value })
            if (try? parse(input)) != nil { throw Invalid.document }
        }
    }
}

private struct CanvasSketch: View {
    let marks: [LiveCanvas.Mark]
    var strokes: [[CGPoint]] = []

    private func pigment(_ ink: LiveCanvas.Ink) -> Color {
        switch ink {
        case .ink: return .black
        case .teal: return Color(red: 0, green: 0.42, blue: 0.40)
        case .blue: return Color(red: 0.1, green: 0.36, blue: 0.68)
        case .amber: return Color(red: 0.62, green: 0.31, blue: 0)
        case .rose: return Color(red: 0.72, green: 0.16, blue: 0.34)
        }
    }

    private func draw(_ mark: LiveCanvas.Mark, in context: GraphicsContext, unit: CGFloat) {
        let ink = pigment(mark.color)
        let start = CGPoint(x: CGFloat(mark.x) * unit, y: CGFloat(mark.y) * unit)
        let end = CGPoint(x: CGFloat(mark.x2) * unit, y: CGFloat(mark.y2) * unit)
        let thickness = max(1.3, unit * 0.38)
        if mark.kind == .line || mark.kind == .arrow {
            var path = Path()
            path.move(to: start)
            path.addLine(to: end)
            if mark.kind == .arrow {
                let dx = end.x - start.x, dy = end.y - start.y
                let angle = atan2(dy, dx)
                let length = min(unit * 2.2, hypot(dx, dy) * 0.45)
                for offset: CGFloat in [-0.48, 0.48] {
                    path.move(to: end)
                    path.addLine(to: CGPoint(x: end.x - length * cos(angle + offset),
                                             y: end.y - length * sin(angle + offset)))
                }
            }
            context.stroke(path, with: .color(.white), style: StrokeStyle(lineWidth: thickness + 3, lineCap: .round))
            context.stroke(path, with: .color(ink), style: StrokeStyle(lineWidth: thickness, lineCap: .round))
            return
        }
        let rect = CGRect(x: start.x, y: start.y, width: end.x - start.x, height: end.y - start.y)
        if mark.kind != .label {
            let path = mark.kind == .oval ? Path(ellipseIn: rect) : Path(roundedRect: rect, cornerRadius: unit * 2)
            context.stroke(path, with: .color(.white), lineWidth: thickness + 3)
            context.stroke(path, with: .color(ink), lineWidth: thickness)
        }
        guard !mark.label.isEmpty else { return }
        let font = Font.system(size: unit * (mark.kind == .label ? 2.65 : 3.2), weight: .semibold, design: .rounded)
        let label = context.resolve(Text(verbatim: mark.label).font(font).foregroundColor(ink))
        let natural = label.measure(in: CGSize(width: 10000, height: 1000))
        let fit = min(1, rect.width * 0.88 / max(natural.width, 1), rect.height * 0.8 / max(natural.height, 1))
        var local = context
        local.translateBy(x: rect.midX, y: rect.midY)
        local.scaleBy(x: fit, y: fit)
        let bounds = CGRect(x: -natural.width / 2, y: -natural.height / 2,
                            width: natural.width, height: natural.height).insetBy(dx: -unit, dy: -unit * 0.4)
        local.fill(Path(roundedRect: bounds, cornerRadius: unit), with: .color(.white))
        local.draw(label, at: .zero, anchor: .center)
    }

    var body: some View {
        Canvas { context, size in
            let unit = min(size.width / 104, size.height / 64)
            guard unit > 0 else { return }
            var diagram = context
            diagram.translateBy(x: (size.width - unit * 100) / 2, y: (size.height - unit * 60) / 2)
            for mark in marks { draw(mark, in: diagram, unit: unit) }
            for points in strokes where !points.isEmpty {
                var stroke = Path()
                stroke.addLines(points.map { CGPoint(x: $0.x * size.width, y: $0.y * size.height) })
                for (width, color) in [(CGFloat(5.5), Color.white), (CGFloat(2.5), Color.black)] {
                    context.stroke(stroke, with: .color(color),
                                   style: StrokeStyle(lineWidth: width, lineCap: .round, lineJoin: .round))
                }
            }
        }
        .aspectRatio(104.0 / 64, contentMode: .fit)
        .accessibilityElement(children: .ignore)
        .accessibilityLabel("Drawing")
        .accessibilityValue(Text(verbatim: marks.map(\.label).filter { !$0.isEmpty }.joined(separator: ", ")))
    }
}

struct LiveCanvasView: View {
    let canvas: LiveCanvas
    var hide: (() -> Void)? = nil
    var close: (() -> Void)? = nil

    var body: some View {
        CanvasPage(canvas: canvas, hide: hide, close: close).id(canvas)
    }
}

private struct PaperEntrance: ViewModifier {
    let order: Int
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @State private var visible = false

    func body(content: Content) -> some View {
        content
            .opacity(visible || reduceMotion ? 1 : 0)
            .offset(y: visible || reduceMotion ? 0 : 5)
            .onAppear {
                guard !visible else { return }
                if reduceMotion { visible = true }
                else {
                    withAnimation(.easeOut(duration: 0.23).delay(min(Double(order) * 0.055, 0.44))) {
                        visible = true
                    }
                }
            }
    }
}

private struct CanvasGrip: NSViewRepresentable {
    final class Grip: NSView {
        override func mouseDown(with event: NSEvent) { window?.performDrag(with: event) }
    }
    func makeNSView(context: Context) -> Grip { Grip() }
    func updateNSView(_ view: Grip, context: Context) {}
}

private extension View {
    func chip() -> some View {
        padding(.horizontal, 10).padding(.vertical, 5)
            .background(.white, in: RoundedRectangle(cornerRadius: 13, style: .continuous))
    }
}

private struct CanvasPage: View {
    let canvas: LiveCanvas
    let hide: (() -> Void)?
    let close: (() -> Void)?
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @State private var completed: Set<Int> = []
    @State private var copied = ""
    // Local annotations live only in this view. A replacement from Live clears them.
    @State private var editing = false
    @State private var drawing = false
    @State private var edits: [Int: String] = [:]
    @State private var strokes: [[CGPoint]] = []
    @State private var pending: [CGPoint] = []
    private let accent = Color(red: 0.08, green: 0.38, blue: 0.32)
    private let ink = Color(red: 0.10, green: 0.12, blue: 0.14)

    private func field(_ index: Int, _ original: String) -> some View {
        TextField("Write here", text: Binding(get: { edits[index] ?? original },
            set: { edits[index] = String($0.prefix(8192)) }), axis: .vertical)
            .textFieldStyle(.plain).lineLimit(1...12)
    }

    private func copyText() {
        let list = canvas.items.enumerated().map { index, text in
            let prefix = canvas.style == .numbered ? "\(index + 1)." : (completed.contains(index) ? "[x]" : "[ ]")
            return prefix + " " + (edits[index] ?? text)
        }.joined(separator: "\n")
        let content = [edits[-2] ?? canvas.title, edits[-1] ?? canvas.text, list]
            .filter { !$0.isEmpty }.joined(separator: "\n\n")
        let board = NSPasteboard.general
        board.clearContents()
        copied = board.setString(content, forType: .string) ? "text" : "failed"
    }

    private func copyDrawing() {
        let picture = CanvasSketch(marks: canvas.drawing, strokes: strokes).frame(width: 1040, height: 640)
        let renderer = ImageRenderer(content: picture)
        renderer.scale = 2
        guard let image = renderer.nsImage else { copied = "failed"; return }
        let board = NSPasteboard.general
        board.clearContents()
        copied = board.writeObjects([image]) ? "drawing" : "failed"
    }

    private func control(_ symbol: String, _ name: String, active: Bool = false,
                         action: @escaping () -> Void) -> some View {
        Button(action: action) {
            Image(systemName: symbol).frame(width: 26, height: 26)
                .foregroundStyle(active ? accent : ink)
                .background(active ? accent.opacity(0.15) : Color.clear, in: Circle())
                .background(.white, in: Circle()).contentShape(Circle())
        }
        .buttonStyle(.plain).help(name).accessibilityLabel(Text(name))
    }

    private var controls: some View {
        HStack(spacing: 5) {
            Image(systemName: "line.3.horizontal").frame(width: 34, height: 26)
                .background(.white, in: Capsule()).overlay(CanvasGrip()).help("Move canvas")
            control("textformat", "Edit locally", active: editing) {
                editing.toggle()
                drawing = false
            }
            control("pencil.tip", "Draw locally", active: drawing) {
                drawing.toggle()
                editing = false
            }
            if !strokes.isEmpty {
                control("arrow.uturn.backward", "Undo last stroke") { _ = strokes.popLast() }
            }
            control(copied == "text" ? "checkmark" : "doc.on.doc", "Copy text", action: copyText)
            if !canvas.drawing.isEmpty || !strokes.isEmpty {
                control(copied == "drawing" ? "checkmark" : "photo.on.rectangle", "Copy drawing", action: copyDrawing)
            }
            Spacer(minLength: 0)
            if let hide { control("minus", "Hide canvas", action: hide) }
            if let close { control("xmark", "Clear and close", action: close) }
        }
        .font(.system(size: 12, weight: .medium))
        .task(id: copied) {
            guard !copied.isEmpty else { return }
            try? await Task.sleep(for: .seconds(2))
            if !Task.isCancelled { copied = "" }
        }
    }

    private var sketch: some View {
        CanvasSketch(marks: canvas.drawing, strokes: pending.isEmpty ? strokes : strokes + [pending])
            .overlay {
                if drawing {
                    GeometryReader { proxy in
                        RoundedRectangle(cornerRadius: 12)
                            .strokeBorder(ink, style: StrokeStyle(lineWidth: 1, dash: [4, 5]))
                            .contentShape(Rectangle())
                            .gesture(DragGesture(minimumDistance: 0).onChanged { drag in
                                guard pending.count < 2048, strokes.count < 64 else { return }
                                pending.append(CGPoint(x: drag.location.x / max(1, proxy.size.width),
                                                       y: drag.location.y / max(1, proxy.size.height)))
                            }.onEnded { _ in
                                if pending.count > 1 { strokes.append(pending) }
                                pending = []
                            })
                    }
                }
            }
            .clipped()
    }

    private func row(_ index: Int) -> some View {
        let checked = completed.contains(index)
        return HStack(alignment: .firstTextBaseline, spacing: 9) {
            if canvas.style == .numbered {
                Text("\(index + 1)").font(.system(size: 13, weight: .semibold, design: .rounded))
                    .foregroundStyle(accent).frame(width: 22, height: 22)
                    .background(accent.opacity(0.1), in: Circle())
            } else {
                Button {
                    withAnimation(reduceMotion ? nil : .snappy(duration: 0.22)) {
                        if checked { _ = completed.remove(index) } else { _ = completed.insert(index) }
                    }
                } label: {
                    Image(systemName: checked ? "checkmark.circle.fill" : "circle")
                        .font(.system(size: 17, weight: .medium))
                        .foregroundStyle(checked ? accent : ink.opacity(0.45))
                        .frame(width: 22, height: 22)
                }
                .buttonStyle(.plain)
                .accessibilityLabel(Text(verbatim: canvas.items[index]))
                .accessibilityValue(checked ? "Complete" : "Incomplete")
            }
            if editing {
                field(index, canvas.items[index])
            } else {
                Text(verbatim: edits[index] ?? canvas.items[index])
                    .strikethrough(checked).foregroundStyle(ink.opacity(checked ? 0.62 : 1))
                    .lineSpacing(3).textSelection(.enabled).fixedSize(horizontal: false, vertical: true)
            }
        }
        .chip()
    }

    var body: some View {
        VStack(spacing: 9) {
            controls
            ScrollView {
                VStack(alignment: .leading, spacing: 8) {
                    Group {
                        if editing { field(-2, canvas.title) }
                        else {
                            Text(verbatim: edits[-2] ?? canvas.title).textSelection(.enabled)
                                .accessibilityAddTraits(.isHeader).fixedSize(horizontal: false, vertical: true)
                        }
                    }
                    .font(.system(size: 19, weight: .semibold, design: .rounded)).chip()
                    if copied == "failed" { Text("Copy failed").font(.caption).chip() }
                    if drawing || !canvas.drawing.isEmpty || !strokes.isEmpty { sketch }
                    if editing {
                        field(-1, canvas.text).chip()
                    } else if !(edits[-1] ?? canvas.text).isEmpty {
                        Text(verbatim: edits[-1] ?? canvas.text).lineSpacing(4)
                            .textSelection(.enabled).fixedSize(horizontal: false, vertical: true)
                            .chip().modifier(PaperEntrance(order: 0))
                    }
                    ForEach(canvas.items.indices, id: \.self) { index in
                        row(index).modifier(PaperEntrance(order: index + 1))
                    }
                }
                .font(.system(size: 15))
                .frame(maxWidth: .infinity, alignment: .leading)
                .padding(.trailing, 10).padding(.bottom, 8)
            }
            .scrollBounceBehavior(.basedOnSize)
        }
        .foregroundStyle(ink)
        .padding(8)
        .environment(\.colorScheme, .light)
    }
}
