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

    var phoneDocument: [String: Any] {
        let marks: [JSON] = drawing.map {
            ["kind": $0.kind.rawValue, "color": $0.color.rawValue, "label": $0.label,
             "x": $0.x, "y": $0.y, "x2": $0.x2, "y2": $0.y2]
        }
        return ["title": title, "text": text, "style": style.rawValue, "items": items, "drawing": marks]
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

// The overlay only receives geometry. It never captures, stores or redraws
// pixels from the user's screen. LiveDesktop and LiveRTC exclude our windows.
@MainActor struct LiveAnnotation {
    private typealias JSON = [String: Any]
    private enum Invalid: Error { case mark, display }
    private enum Kind: String, CaseIterable { case ring, arrow, label, path }
    private struct Mark {
        let kind: Kind
        let points: [CGPoint]
        let label: String
    }
    let frameID: Int
    private let marks: [Mark]
    var isEmpty: Bool { marks.isEmpty }
    private static var overlay: Panel?
    private static var timer: Task<Void, Never>?

    static var tool: [String: Any] {
        let coord: JSON = ["type": "integer", "minimum": 0, "maximum": 16383]
        let point: JSON = ["type": "object", "required": ["x", "y"], "additionalProperties": false,
                           "properties": ["x": coord, "y": coord]]
        let fields: JSON = [
            "kind": ["type": "string", "enum": Kind.allCases.map(\.rawValue)] as JSON,
            "points": ["type": "array", "items": point, "minItems": 1, "maxItems": 32] as JSON,
            "label": ["type": "string"]
        ]
        let mark: JSON = ["type": "object", "required": ["kind", "points", "label"],
                          "properties": fields, "additionalProperties": false]
        let parameters: JSON = [
            "frame_id": ["type": "integer", "minimum": 1, "maximum": LiveProtocol.maxFrameID],
            "marks": ["type": "array", "items": mark, "maxItems": 6] as JSON
        ]
        return [
            "type": "function", "name": "annotate_screen", "strict": true,
            "description": """
            Point out an object on the Mac for ten seconds without clicking. Use the latest screenshot             frame_id and its pixel coordinates from top left. Ring needs top-left and bottom-right corners,             arrow starts at point one and points to point two, label takes one point, path takes 2–32.             Use a short object name or "" for no label. Never draw instructions or simulated UI. [] clears.
            """,
            "parameters": ["type": "object", "required": ["frame_id", "marks"],
                           "properties": parameters, "additionalProperties": false] as JSON
        ]
    }

    static func parse(_ args: String) throws -> LiveAnnotation {
        func integer(_ value: Any?) throws -> Int {
            guard let n = value as? NSNumber, CFGetTypeID(n) != CFBooleanGetTypeID(),
                  let v = Int(exactly: n.doubleValue), (0...16383).contains(v) else { throw Invalid.mark }
            return v
        }
        guard args.utf8.count <= 16384,
              let raw = try JSONSerialization.jsonObject(with: Data(args.utf8)) as? JSON,
              raw.count == 2, let list = raw["marks"] as? [JSON], list.count <= 6 else { throw Invalid.mark }
        let id = try integer(raw["frame_id"])
        guard (1...LiveProtocol.maxFrameID).contains(id) else { throw Invalid.mark }
        let marks = try list.map { item -> Mark in
            guard item.count == 3, let kind = Kind(rawValue: item["kind"] as? String ?? ""),
                  let label = item["label"] as? String, label.utf8.count <= 64,
                  label == label.trimmingCharacters(in: .whitespacesAndNewlines),
                  !label.unicodeScalars.contains(where: CharacterSet.controlCharacters.union(.newlines).contains),
                  let data = item["points"] as? [JSON], (1...32).contains(data.count) else { throw Invalid.mark }
            let points = try data.map { json -> CGPoint in
                guard json.count == 2 else { throw Invalid.mark }
                return try CGPoint(x: integer(json["x"]), y: integer(json["y"]))
            }
            switch kind {
            case .label:
                guard points.count == 1, !label.isEmpty else { throw Invalid.mark }
            case .ring:
                guard points.count == 2, points[0].x < points[1].x, points[0].y < points[1].y else { throw Invalid.mark }
            case .arrow, .path:
                guard (kind == .arrow ? points.count == 2 : points.count >= 2),
                      !zip(points, points.dropFirst()).contains(where: { $0.0 == $0.1 }) else { throw Invalid.mark }
            }
            return Mark(kind: kind, points: points, label: label)
        }
        return LiveAnnotation(frameID: id, marks: marks)
    }

    // Work in flipped view coordinates so scaling also works for a reduced JPEG
    // and when another display is positioned above the primary display.
    private func mapped(width: Int, height: Int, size: CGSize) throws -> [Mark] {
        guard width > 0, height > 0, size.width > 0, size.height > 0 else { throw Invalid.display }
        let w = CGFloat(width), h = CGFloat(height)
        return try marks.map { mark in
            let points = try mark.points.map { p -> CGPoint in
                guard p.x < w, p.y < h else { throw Invalid.mark }
                return CGPoint(x: p.x * size.width / w, y: p.y * size.height / h)
            }
            return Mark(kind: mark.kind, points: points, label: mark.label)
        }
    }

    static func clear() {
        timer?.cancel()
        timer = nil
        overlay?.orderOut(nil)
        overlay = nil
    }

    func draw(width: Int, height: Int) throws {
        if isEmpty { Self.clear(); return }
        guard let screen = NSScreen.screens.first(where: {
            ($0.deviceDescription[NSDeviceDescriptionKey("NSScreenNumber")] as? NSNumber)?.uint32Value == CGMainDisplayID()
        }) else { throw Invalid.display }
        let rect = screen.frame
        let geometry = try mapped(width: width, height: height, size: rect.size)
        Self.clear()
        let panel = Panel(contentRect: rect, styleMask: [.borderless, .nonactivatingPanel], backing: .buffered, defer: false)
        panel.isOpaque = false
        panel.backgroundColor = .clear
        panel.hasShadow = false
        panel.hidesOnDeactivate = false
        panel.ignoresMouseEvents = true
        panel.isExcludedFromWindowsMenu = true
        panel.isReleasedWhenClosed = false
        panel.level = .floating
        panel.collectionBehavior = [.moveToActiveSpace, .fullScreenAuxiliary, .stationary, .ignoresCycle]
        panel.animationBehavior = .none
        let ink = InkView(frame: CGRect(origin: .zero, size: rect.size))
        ink.marks = geometry
        panel.contentView = ink
        panel.setFrame(rect, display: false)
        Self.overlay = panel
        panel.observeChanges()
        let animate = !NSWorkspace.shared.accessibilityDisplayShouldReduceMotion
        if animate { panel.alphaValue = 0 }
        panel.orderFrontRegardless()
        if animate {
            NSAnimationContext.runAnimationGroup { context in
                context.duration = 0.16
                panel.animator().alphaValue = 1
            }
        }
        Self.timer = Task {
            do { try await Task.sleep(for: .seconds(10)) } catch { return }
            if !Task.isCancelled { Self.clear() }
        }
    }

    private final class Panel: NSPanel {
        override var canBecomeKey: Bool { false }
        override var canBecomeMain: Bool { false }
        override func constrainFrameRect(_ frameRect: NSRect, to screen: NSScreen?) -> NSRect { frameRect }
        func observeChanges() {
            NotificationCenter.default.addObserver(self, selector: #selector(resetMarks),
                name: NSApplication.didChangeScreenParametersNotification, object: nil)
            for name in [NSWorkspace.activeSpaceDidChangeNotification, NSWorkspace.didActivateApplicationNotification] {
                NSWorkspace.shared.notificationCenter.addObserver(self, selector: #selector(resetMarks), name: name, object: nil)
            }
        }
        @objc private func resetMarks() {
            if LiveAnnotation.overlay === self { LiveAnnotation.clear() }
        }
    }

    private final class InkView: NSView {
        var marks: [Mark] = []
        override var isFlipped: Bool { true }
        private let mint = NSColor(srgbRed: 0.24, green: 0.99, blue: 0.84, alpha: 1)
        private let navy = NSColor(srgbRed: 0.01, green: 0.12, blue: 0.17, alpha: 0.92)

        override func draw(_ dirtyRect: NSRect) {
            for mark in marks {
                let p = mark.points[0]
                var path = NSBezierPath()
                switch mark.kind {
                case .ring:
                    let q = mark.points[1]
                    let box = CGRect(x: p.x, y: p.y, width: q.x - p.x, height: q.y - p.y)
                    path = NSBezierPath(ovalIn: box.insetBy(dx: -4, dy: -4))
                case .label:
                    path = NSBezierPath(ovalIn: CGRect(x: p.x - 5, y: p.y - 5, width: 10, height: 10))
                case .arrow, .path:
                    path.move(to: p)
                    for q in mark.points.dropFirst() { path.line(to: q) }
                    if mark.kind == .arrow {
                        let q = mark.points[1]
                        let angle = atan2(q.y - p.y, q.x - p.x)
                        let length = min(19, hypot(q.x - p.x, q.y - p.y) * 0.45)
                        for offset: CGFloat in [-0.48, 0.48] {
                            path.move(to: q)
                            path.line(to: CGPoint(x: q.x - length * cos(angle + offset),
                                                  y: q.y - length * sin(angle + offset)))
                        }
                    }
                }
                path.lineCapStyle = .round
                path.lineJoinStyle = .round
                navy.setStroke()
                path.lineWidth = 6.5
                path.stroke()
                mint.setStroke()
                path.lineWidth = 3.5
                path.stroke()
                if !mark.label.isEmpty { caption(mark.label, near: path.bounds) }
            }
        }

        private func caption(_ text: String, near target: CGRect) {
            let words = NSAttributedString(string: text, attributes: [
                .foregroundColor: navy, .font: NSFont.systemFont(ofSize: 14, weight: .semibold)])
            let size = words.size()
            let width = min(size.width + 26, bounds.width - 16), height = size.height + 12
            let x = min(max(8, target.midX - width / 2), bounds.width - width - 8)
            let top = target.minY - height - 10
            let y = top > 8 ? top : min(target.maxY + 10, bounds.height - height - 8)
            let chip = CGRect(x: x, y: y, width: width, height: height)
            let shape = NSBezierPath(roundedRect: chip, xRadius: height / 2, yRadius: height / 2)
            NSColor.white.setFill()
            shape.fill()
            navy.setStroke()
            shape.lineWidth = 1.5
            shape.stroke()
            words.draw(in: chip.insetBy(dx: 12, dy: 5))
        }
    }

    // Protocol and geometry tests do not create a window or access a display.
    static func selfTest() throws {
        func input(_ marks: [JSON], id: Any = 1) throws -> String {
            String(decoding: try JSONSerialization.data(withJSONObject: ["frame_id": id, "marks": marks] as JSON), as: UTF8.self)
        }
        let start = ["x": 40, "y": 30], end = ["x": 400, "y": 300]
        let ring: JSON = ["kind": "ring", "points": [start, end], "label": "Fish"]
        let marks: [JSON] = [ring, ["kind": "path", "points": [start, end, start], "label": ""],
                             ["kind": "label", "points": [end], "label": "Sea"],
                             ["kind": "arrow", "points": [end, start], "label": ""]]
        let note = try parse(input(marks))
        let size = CGSize(width: 1600, height: 900)
        let scaled = try note.mapped(width: 800, height: 600, size: size)
        guard JSONSerialization.isValidJSONObject(tool), note.frameID == 1, scaled.count == 4,
              scaled[0].points == [CGPoint(x: 80, y: 45), CGPoint(x: 800, y: 450)],
              (try? note.mapped(width: 400, height: 600, size: size)) == nil,
              (try? note.mapped(width: 800, height: 300, size: size)) == nil,
              try parse(input([])).isEmpty else { throw Invalid.mark }
        for id: Any in [true, 0, LiveProtocol.maxFrameID + 1, 1.1] {
            if (try? parse(input(marks, id: id))) != nil { throw Invalid.mark }
        }
        for change: JSON in [["label": "Bad\nlabel"], ["label": String(repeating: "a", count: 65)],
                             ["url": "invalid"], ["kind": "button"], ["points": [start]],
                             ["points": [end, start]], ["points": [["x": true, "y": 2] as JSON, end]],
                             ["kind": "path", "points": [start, start]]] {
            let item = ring.merging(change) { _, value in value }
            if (try? parse(input([item]))) != nil { throw Invalid.mark }
        }
        if (try? parse(input(Array(repeating: ring, count: 7)))) != nil { throw Invalid.mark }
    }
}
