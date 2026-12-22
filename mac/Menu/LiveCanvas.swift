import AppKit
import Foundation
import SwiftUI

// A replacement document or an additional set of layers. No markup, remote assets or executable
// drawing commands. Empty strings and arrays omit unused sections.
struct LiveCanvas: Hashable, Sendable {
    enum Style: String, Sendable { case numbered, checklist }
    enum Kind: String, CaseIterable, Sendable { case box, oval, line, arrow, label, path }
    typealias Ink = CanvasPaint
    struct Mark: Hashable, Sendable {
        let kind: Kind
        let color: Ink
        let x, y, x2, y2: Int
        let label: String
        var fill: Ink = .none
        var width: Double = 0.55
        var vector: CanvasPath?
    }

    let title: String
    let text: String
    let style: Style
    let items: [String]
    let drawing: [Mark]
    var append = false
    var drawingOnly: Bool { !drawing.isEmpty && text.isEmpty && items.isEmpty }

    // Only preview complete, validated marks. Never run a tool, publish to
    // History or replace the editable document from a partial response.
    struct Stream {
        let itemID: String
        let callID: String
        private var bytes = Data()
        private var count = 0

        init(itemID: String, callID: String) {
            self.itemID = itemID
            self.callID = callID
        }

        mutating func receive(_ chunk: String) -> LiveCanvas? {
            guard bytes.count + chunk.utf8.count <= 16_384 else { count = 96; return nil }
            guard count < 96 else { return nil }
            bytes.append(contentsOf: chunk.utf8)
            guard chunk.utf8.contains(125), let end = bytes.lastIndex(of: 125) else { return nil }
            // Strict schema emits drawing last. Close just the array and
            // object, falling back to the final item for other field orders.
            let prefix = String(decoding: bytes[...end], as: UTF8.self)
            guard let page = try? LiveCanvas.parse(prefix + "]}"),
                  page.drawingOnly, page.drawing.count > count else { return nil }
            count = page.drawing.count
            return page
        }
    }

    private enum Invalid: Error { case document }
    private typealias JSON = [String: Any]
    private static let fields = ["title", "text", "style", "items", "drawing"]
    private static let markFields = ["kind", "color", "x", "y", "x2", "y2", "label"]

    static var tool: [String: Any] {
        let x: JSON = ["type": "integer", "minimum": 0, "maximum": 100]
        let y: JSON = ["type": "integer", "minimum": 0, "maximum": 60]
        let string: JSON = ["type": "string"]
        let paint: JSON = ["type": "string", "description": "Any #RRGGBB, named color like green, or none"]
        let weight: JSON = ["type": "number", "minimum": 0, "maximum": 10]
        func shape(_ fields: JSON) -> JSON {
            ["type": "object", "additionalProperties": false, "required": fields.keys.sorted(), "properties": fields]
        }
        let regular = shape([
            "kind": ["type": "string", "enum": Kind.allCases.filter { $0 != .path }.map(\.rawValue)] as JSON,
            "color": paint, "fill": paint, "width": weight,
            "x": x, "y": y, "x2": x, "y2": y, "label": string
        ])
        let vector = shape([
            "kind": ["type": "string", "enum": ["path"]] as JSON,
            "color": paint, "fill": paint, "width": weight, "d": string
        ])
        let mark: JSON = ["anyOf": [regular, vector]]
        let properties: JSON = [
            "append": ["type": "boolean"], "title": string, "text": string,
            "style": ["type": "string", "enum": ["numbered", "checklist"]],
            "items": ["type": "array", "items": string, "maxItems": 24] as JSON,
            "drawing": ["type": "array", "items": mark, "maxItems": 96] as JSON
        ]
        return [
            "type": "function", "name": "update_canvas", "strict": true,
            "description": """
            Start with append=false. For drawings use title, text="" and items=[]: this paints a transparent layer over the whole Mac display. For documents include text or items. Never imitate UI.
            Emit fields in schema order, drawing last. Each finished mark can appear immediately. Use separate marks for successive strokes.
            Draw back to front on a 100 × 60 viewBox from top left. Use any #RRGGBB colors.
            color is the stroke or text, fill is the interior. Use none for no paint. width in grid units, 0.5 typical.
            For freeform shapes use path with SVG d commands M L H V C Q Z, e.g. M20 50 Q50 0 80 50 Z.
            For lines/arrows give endpoints and empty label. For box, oval or label provide bounding corners.
            After a board move or view change, inspect the new position. If guidance is still needed, redraw with append=false. Otherwise hide stale marks with set_canvas_visibility(false).
            Only use append=true for additional layers on the same unchanged view with the same title, only new marks, empty text and items.
            Max 96 marks total. Keep each call under 1800 tokens. No XML, scripts or external resources.
            """,
            "parameters": ["type": "object", "properties": properties, "required": fields + ["append"],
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
        guard let kind = Kind(rawValue: raw["kind"] as? String ?? ""),
              let color = Ink(rawValue: raw["color"] as? String ?? ""),
              let fill = Ink(rawValue: (raw["fill"] ?? "none") as? String ?? ""),
              let number = (raw["width"] ?? 0.55) as? NSNumber, CFGetTypeID(number) != CFBooleanGetTypeID(),
              (0...10).contains(number.doubleValue) else { throw Invalid.document }
        let width = number.doubleValue
        let stroked = color != .none && width > 0
        if kind == .path {
            let fields: Set<String> = ["kind", "color", "fill", "width", "d"]
            // A companion document also includes the unused primitive fields.
            if Set(raw.keys) != fields {
                guard Set(raw.keys) == fields.union(markFields), raw["label"] as? String == "" else {
                    throw Invalid.document
                }
                for key in ["x", "y", "x2", "y2"] { _ = try coordinate(key, 0) }
            }
            guard stroked || fill != .none, let data = raw["d"] as? String,
                  let vector = CanvasPath(data) else { throw Invalid.document }
            return Mark(kind: kind, color: color, x: 0, y: 0, x2: 0, y2: 0, label: "",
                        fill: fill, width: width, vector: vector)
        }
        guard Set(raw.keys).isSubset(of: Set(markFields + ["fill", "width", "d"])),
              (raw["d"] ?? "") as? String == "",
              let caption = raw["label"] as? String else { throw Invalid.document }
        let label = try clean(caption, limit: 96)
        let x = try coordinate("x", 100), y = try coordinate("y", 60)
        let x2 = try coordinate("x2", 100), y2 = try coordinate("y2", 60)
        switch kind {
        case .line, .arrow:
            guard stroked, label.isEmpty, x != x2 || y != y2 else { throw Invalid.document }
        case .box, .oval, .label:
            guard x < x2, y < y2, label.isEmpty || color != .none,
                  kind == .label ? !label.isEmpty : (stroked || fill != .none) else { throw Invalid.document }
        case .path: throw Invalid.document
        }
        return Mark(kind: kind, color: color, x: x, y: y, x2: x2, y2: y2, label: label, fill: fill, width: width)
    }

    static func parse(_ args: String) throws -> LiveCanvas {
        guard args.utf8.count <= 16_384,
              let raw = try JSONSerialization.jsonObject(with: Data(args.utf8)) as? JSON,
              Set(raw.keys).isSubset(of: Set(fields + ["append"])), let heading = raw["title"] as? String,
              let prose = raw["text"] as? String,
              let style = Style(rawValue: raw["style"] as? String ?? ""),
              let items = raw["items"] as? [String], items.count <= 24,
              let marks = raw["drawing"] as? [JSON], marks.count <= 96 else { throw Invalid.document }
        guard let append = (raw["append"] ?? false) as? NSNumber,
              CFGetTypeID(append) == CFBooleanGetTypeID() else { throw Invalid.document }
        let title = try clean(heading, limit: 180)
        let text = try clean(prose, limit: 8192, multiline: true)
        let rows = try items.map { try clean($0, limit: 640) }
        guard !title.isEmpty, !rows.contains(""),
              !text.isEmpty || !rows.isEmpty || !marks.isEmpty else { throw Invalid.document }
        guard !append.boolValue || (text.isEmpty && rows.isEmpty && !marks.isEmpty) else { throw Invalid.document }
        return LiveCanvas(title: title, text: text, style: style, items: rows,
                          drawing: try marks.map(parseMark), append: append.boolValue)
    }

    func composed(over current: LiveCanvas?) throws -> LiveCanvas {
        var result = self
        if append {
            guard let current, current.title == title, current.drawing.count + drawing.count <= 96 else {
                throw Invalid.document
            }
            result = LiveCanvas(title: title, text: current.text, style: current.style,
                                items: current.items, drawing: current.drawing + drawing)
        }
        guard try JSONSerialization.data(withJSONObject: result.phoneDocument, options: [.withoutEscapingSlashes]).count <= 16384
        else { throw Invalid.document }
        return result
    }

    var phoneDocument: [String: Any] {
        let marks: [JSON] = drawing.map {
            ["kind": $0.kind.rawValue, "color": $0.color.rawValue, "label": $0.label,
             "x": $0.x, "y": $0.y, "x2": $0.x2, "y2": $0.y2,
             "d": $0.vector?.svg ?? "", "fill": $0.fill.rawValue, "width": $0.width]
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

extension LiveCanvas {
    // Only generate SVG from validated geometry and resolved colors. User
    // and model strings are plain text, never raw elements or attributes.
    func svg(strokes: [CanvasStroke]) -> String {
        func escape(_ value: String) -> String {
            value.replacingOccurrences(of: "&", with: "&amp;")
                .replacingOccurrences(of: "<", with: "&lt;")
                .replacingOccurrences(of: ">", with: "&gt;")
        }
        var body = [#"<svg xmlns="http://www.w3.org/2000/svg" width="1040" height="640" viewBox="-2 -2 104 64" stroke-linejoin="round" stroke-linecap="round">"#,
                    "<title>" + escape(title) + "</title>"]
        for mark in drawing {
            let paint = #"stroke="\#(mark.color.svg)" fill="\#(mark.fill.svg)" stroke-width="\#(mark.width)""#
            let w = mark.x2 - mark.x, h = mark.y2 - mark.y
            let cx = Double(mark.x) + Double(w) / 2, cy = Double(mark.y) + Double(h) / 2
            switch mark.kind {
            case .path:
                if let vector = mark.vector { body.append(#"<path d="\#(vector.svg)" \#(paint)/>"#) }
            case .box, .label:
                if mark.kind == .label && mark.fill == .none {
                    body.append(#"<rect x="\#(mark.x)" y="\#(mark.y)" width="\#(w)" height="\#(h)" rx="2" fill="white"/>"#)
                } else {
                    let style = mark.kind == .label ? "fill=\"\(mark.fill.svg)\"" : paint
                    body.append(#"<rect x="\#(mark.x)" y="\#(mark.y)" width="\#(w)" height="\#(h)" rx="2" \#(style)/>"#)
                }
            case .oval:
                body.append(#"<ellipse cx="\#(cx)" cy="\#(cy)" rx="\#(Double(w)/2)" ry="\#(Double(h)/2)" \#(paint)/>"#)
            case .line, .arrow:
                var data = "M\(mark.x) \(mark.y)L\(mark.x2) \(mark.y2)"
                for point in mark.arrowTips { data += "M\(mark.x2) \(mark.y2)L\(point.x) \(point.y)" }
                body.append(#"<path d="\#(data)" stroke="\#(mark.color.svg)" fill="none" stroke-width="\#(mark.width)"/>"#)
            }
            if !mark.label.isEmpty {
                let font = min(mark.kind == .label ? 2.65 : 3.2, Double(h)*0.7, Double(w)*1.45/Double(mark.label.count))
                body.append(#"<text x="\#(cx)" y="\#(cy)" font-family="system-ui,sans-serif" text-anchor="middle" dominant-baseline="central" font-size="\#(font)" font-weight="600" fill="\#(mark.color.svg)">\#(escape(mark.label))</text>"#)
            }
        }
        for stroke in strokes where !stroke.points.isEmpty {
            guard let c = NSColor(stroke.color).usingColorSpace(.sRGB) else { continue }
            let rgb = [c.redComponent, c.greenComponent, c.blueComponent].map { Int((min(1, max(0, $0)) * 255).rounded()) }
            let ink = String(format: "#%02X%02X%02X", rgb[0], rgb[1], rgb[2])
            let points = stroke.points.map { "\($0.x * 104 - 2),\($0.y * 64 - 2)" }.joined(separator: " ")
            body.append(#"<polyline points="\#(points)" stroke="\#(ink)" stroke-width="\#(stroke.width)" fill="none"/>"#)
        }
        return (body + ["</svg>"]).joined(separator: "\n")
    }
}

private extension LiveCanvas.Mark {
    var arrowTips: [CGPoint] {
        guard kind == .arrow else { return [] }
        let dx = CGFloat(x2 - x), dy = CGFloat(y2 - y)
        let angle = atan2(dy, dx)
        let length = min(3, hypot(dx, dy) * 0.5)
        return [CGFloat(-0.5), 0.5].map { offset in
            CGPoint(x: CGFloat(x2) - length * cos(angle + offset),
                    y: CGFloat(y2) - length * sin(angle + offset))
        }
    }
}

struct CanvasSketch: View {
    let marks: [LiveCanvas.Mark]
    var strokes: [CanvasStroke] = []
    var fullDisplay = false

    private func draw(_ mark: LiveCanvas.Mark, in context: GraphicsContext, unit: CGFloat) {
        let ink = mark.color.color
        var local = context
        local.scaleBy(x: unit, y: unit)
        let start = CGPoint(x: mark.x, y: mark.y)
        let end = CGPoint(x: mark.x2, y: mark.y2)
        let rect = CGRect(x: mark.x, y: mark.y, width: mark.x2 - mark.x, height: mark.y2 - mark.y)
        let shape: Path
        switch mark.kind {
        case .path:
            guard let vector = mark.vector else { return }
            shape = vector.path
        case .line, .arrow:
            var line = Path()
            line.move(to: start)
            line.addLine(to: end)
            for point in mark.arrowTips {
                line.move(to: end)
                line.addLine(to: point)
            }
            shape = line
        case .oval: shape = Path(ellipseIn: rect)
        case .box, .label: shape = Path(roundedRect: rect, cornerRadius: 2)
        }
        if mark.kind != .line && mark.kind != .arrow {
            let fill = mark.kind == .label && mark.fill == .none ? Color.white : mark.fill.color
            local.fill(shape, with: .color(fill))
        }
        if mark.kind != .label && mark.width > 0 && mark.color != .none {
            local.stroke(shape, with: .color(ink), style: StrokeStyle(lineWidth: CGFloat(mark.width), lineCap: .round, lineJoin: .round))
        }
        guard !mark.label.isEmpty else { return }
        let font = Font.system(size: mark.kind == .label ? 26.5 : 32, weight: .semibold, design: .rounded)
        let label = local.resolve(Text(verbatim: mark.label).font(font).foregroundColor(ink))
        let natural = label.measure(in: CGSize(width: 10000, height: 1000))
        let fit = min(0.1, rect.width * 0.88 / max(natural.width, 1), rect.height * 0.8 / max(natural.height, 1))
        local.translateBy(x: rect.midX, y: rect.midY)
        local.scaleBy(x: fit, y: fit)
        local.draw(label, at: .zero, anchor: .center)
    }

    var body: some View {
        let surface = Canvas { context, size in
            let unit = min(size.width / 104, size.height / 64)
            guard unit > 0 else { return }
            var diagram = context
            if fullDisplay {
                diagram.scaleBy(x: size.width / (100 * unit), y: size.height / (60 * unit))
            } else {
                diagram.translateBy(x: (size.width - unit * 100) / 2, y: (size.height - unit * 60) / 2)
            }
            for mark in marks { draw(mark, in: diagram, unit: unit) }
            for line in strokes where !line.points.isEmpty {
                var stroke = Path()
                stroke.addLines(line.points.map { CGPoint(x: $0.x * size.width, y: $0.y * size.height) })
                context.stroke(stroke, with: .color(line.color),
                               style: StrokeStyle(lineWidth: line.width * unit, lineCap: .round, lineJoin: .round))
            }
        }
        .accessibilityElement(children: .ignore)
        .accessibilityLabel("Drawing")
        .accessibilityValue(Text(verbatim: marks.map(\.label).filter { !$0.isEmpty }.joined(separator: ", ")))
        if fullDisplay { surface }
        else { surface.aspectRatio(104.0 / 64, contentMode: .fit) }
    }
}

struct CanvasStroke {
    var points: [CGPoint]
    var color: Color
    // Same units as the vector grid. Positions span the padded drawing area.
    var width: CGFloat
}

struct LiveCanvasView: View {
    let canvas: LiveCanvas
    var close: (() -> Void)? = nil
    var clear: (() -> Void)? = nil
    var expanded = false
    var resize: (() -> Void)? = nil
    var export: ((String, String) -> Void)? = nil
    var editingText: ((Bool) -> Void)? = nil

    var body: some View {
        CanvasPage(canvas: canvas, close: close, clear: clear, expanded: expanded,
                   resize: resize, export: export, editingText: editingText)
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
    let close: (() -> Void)?
    let clear: (() -> Void)?
    let expanded: Bool
    let resize: (() -> Void)?
    let export: ((String, String) -> Void)?
    let editingText: ((Bool) -> Void)?
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @State private var completed: Set<Int> = []
    @State private var copied = ""
    // Local annotations live only in this view. A replacement from Live clears them.
    @State private var editing = false
    @State private var drawing = false
    @State private var edits: [Int: String] = [:]
    @State private var strokes: [CanvasStroke] = []
    @State private var redo: [CanvasStroke] = []
    @State private var pending: CanvasStroke?
    @State private var pen = Color.black
    @State private var width: CGFloat = 0.6
    @State private var confirmingClear = false
    private var hasDrawing: Bool { !canvas.drawing.isEmpty || !strokes.isEmpty }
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
        HStack(spacing: 3) {
            Image(systemName: "line.3.horizontal").frame(width: 30, height: 26)
                .background(.white, in: Capsule()).overlay(CanvasGrip()).help("Move canvas")
            control("textformat", "Edit locally", active: editing) {
                editing.toggle()
                drawing = false
            }
            control("pencil.tip", "Draw locally", active: drawing) {
                drawing.toggle()
                editing = false
            }
            control(copied == "text" ? "checkmark" : "doc.on.doc", "Copy text", action: copyText)
            if hasDrawing {
                control(copied == "drawing" ? "checkmark" : "photo.on.rectangle", "Copy drawing", action: copyDrawing)
                if let export {
                    Button { export(edits[-2] ?? canvas.title, canvas.svg(strokes: strokes)) } label: {
                        Label("SVG", systemImage: "arrow.down.to.line")
                            .frame(width: 58, height: 26).background(.white, in: Capsule())
                    }
                    .buttonStyle(.plain).help("Save drawing as SVG").accessibilityLabel("Save drawing as SVG")
                }
            }
            Spacer(minLength: 0)
            if let clear {
                control("trash", "Clear canvas") { confirmingClear = true }
                    .alert("Clear this canvas?", isPresented: $confirmingClear) {
                        Button("Cancel", role: .cancel) {}
                        Button("Clear", role: .destructive, action: clear)
                    } message: { Text("This removes the drawing, text and local edits.") }
            }
            if let resize {
                control(expanded ? "arrow.down.right.and.arrow.up.left" : "arrow.up.left.and.arrow.down.right",
                        expanded ? "Restore canvas size" : "Enlarge canvas", action: resize)
            }
            if let close { control("xmark", "Close canvas (⌘W)", action: close) }
        }
        .font(.system(size: 12, weight: .medium))
        .task(id: copied) {
            guard !copied.isEmpty else { return }
            try? await Task.sleep(for: .seconds(2))
            if !Task.isCancelled { copied = "" }
        }
    }

    private var penTools: some View {
        HStack(spacing: 8) {
            ColorPicker("Pen color", selection: $pen, supportsOpacity: false)
                .labelsHidden().help("Choose any pen color")
            Divider().frame(height: 16)
            ForEach([CGFloat(0.3), 0.6, 1.2], id: \.self) { size in
                Button { width = size } label: {
                    Circle().fill(ink).frame(width: size * 9, height: size * 9)
                        .frame(width: 24, height: 24)
                        .background(width == size ? accent.opacity(0.16) : Color.clear, in: Circle())
                        .contentShape(Circle())
                }
                .buttonStyle(.plain)
                .accessibilityLabel(size < 0.6 ? "Fine" : size == 0.6 ? "Medium" : "Bold")
                .accessibilityAddTraits(width == size ? .isSelected : [])
            }
            Divider().frame(height: 16)
            control("arrow.uturn.backward", "Undo stroke") {
                if let last = strokes.popLast() { redo.append(last) }
            }.disabled(strokes.isEmpty).opacity(strokes.isEmpty ? 0.35 : 1)
            control("arrow.uturn.forward", "Redo stroke") {
                if let last = redo.popLast() { strokes.append(last) }
            }.disabled(redo.isEmpty).opacity(redo.isEmpty ? 0.35 : 1)
        }
        .font(.system(size: 12, weight: .medium))
        .chip()
    }

    private var sketch: some View {
        CanvasSketch(marks: canvas.drawing, strokes: pending.map { strokes + [$0] } ?? strokes)
            .overlay {
                if drawing {
                    GeometryReader { proxy in
                        RoundedRectangle(cornerRadius: 12)
                            .strokeBorder(ink, style: StrokeStyle(lineWidth: 1, dash: [4, 5]))
                            .contentShape(Rectangle())
                            .gesture(DragGesture(minimumDistance: 0).onChanged { drag in
                                if pending == nil { pending = CanvasStroke(points: [], color: pen, width: width) }
                                let point = CGPoint(x: min(1, max(0, drag.location.x / max(1, proxy.size.width))),
                                                    y: min(1, max(0, drag.location.y / max(1, proxy.size.height))))
                                if pending?.points.last != point { pending?.points.append(point) }
                            }.onEnded { _ in
                                guard var stroke = pending, let first = stroke.points.first else { return }
                                if stroke.points.count == 1 {
                                    stroke.points.append(CGPoint(x: first.x < 0.5 ? first.x + 0.0001 : first.x - 0.0001, y: first.y))
                                }
                                strokes.append(stroke)
                                redo.removeAll()
                                pending = nil
                            })
                            .onDisappear { pending = nil }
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
            if drawing { penTools }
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
                    if drawing || hasDrawing { sketch }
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
        .onChange(of: editing) { _, value in editingText?(value) }
        .padding(8)
        .environment(\.colorScheme, .light)
    }
}

// The overlay only receives geometry. It never captures, stores or redraws
// pixels from the user's screen. LiveDesktop and LiveRTC exclude our windows.
@MainActor struct LiveAnnotation {
    private typealias JSON = [String: Any]
    private enum Invalid: Error { case mark, display }
    private enum Kind: String, CaseIterable { case ring, arrow, label, path, flash }
    private struct Mark {
        let kind: Kind
        let points: [CGPoint]
        let label: String
        let paint: CanvasPaint
    }
    let frameID: Int
    private let marks: [Mark]
    var isEmpty: Bool { marks.isEmpty }
    private static var overlay: Panel?
    private static var timer: Task<Void, Never>?

    static func tool(video: Bool) -> [String: Any] {
        let coord: JSON = ["type": "integer", "minimum": 0, "maximum": 16383]
        let point: JSON = ["type": "object", "required": ["x", "y"], "additionalProperties": false,
                           "properties": ["x": coord, "y": coord]]
        let fields: JSON = [
            "kind": ["type": "string", "enum": Kind.allCases.map(\.rawValue)] as JSON,
            "points": ["type": "array", "items": point, "minItems": 1, "maxItems": 32] as JSON,
            "label": ["type": "string"],
            "color": ["type": "string", "description": "Color name or #RRGGBB, e.g. yellow"]
        ]
        let mark: JSON = ["type": "object", "required": ["kind", "points", "label", "color"],
                          "properties": fields, "additionalProperties": false]
        let parameters: JSON = [
            "frame_id": ["type": "integer", "minimum": video ? 0 : 1, "maximum": LiveProtocol.maxFrameID],
            "marks": ["type": "array", "items": mark, "maxItems": 6] as JSON
        ]
        return [
            "type": "function", "name": "annotate_screen", "strict": true,
            "description": """
            Mark the whole Mac display for ten seconds. \(video ? "Use frame_id 0 with live video x,y each 0–999 from top left. No screenshot." : "Use the latest numbered frame and pixel coordinates from top left.")
            Ring takes opposite corners from top left, arrow takes start and end, label or flash (gentle pulse) takes one point, path takes 2–32. Use a short name or "". No instructions or simulated UI. [] clears.
            """,
            "parameters": ["type": "object", "required": ["frame_id", "marks"],
                           "properties": parameters, "additionalProperties": false] as JSON
        ]
    }

    static func parse(_ args: String, video: Bool = false) throws -> LiveAnnotation {
        func integer(_ value: Any?) throws -> Int {
            guard let n = value as? NSNumber, CFGetTypeID(n) != CFBooleanGetTypeID(),
                  let v = Int(exactly: n.doubleValue), (0...16383).contains(v) else { throw Invalid.mark }
            return v
        }
        guard args.utf8.count <= 16384,
              let raw = try JSONSerialization.jsonObject(with: Data(args.utf8)) as? JSON,
              raw.count == 2, let list = raw["marks"] as? [JSON], list.count <= 6 else { throw Invalid.mark }
        let id = try integer(raw["frame_id"])
        guard ((video ? 0 : 1)...LiveProtocol.maxFrameID).contains(id) else { throw Invalid.mark }
        let marks = try list.map { item -> Mark in
            guard item.count == (item["color"] == nil ? 3 : 4),
                  let paint = CanvasPaint(rawValue: (item["color"] ?? "#3DFCD6") as? String ?? ""), paint != .none,
                  let kind = Kind(rawValue: item["kind"] as? String ?? ""),
                  let label = item["label"] as? String, label.utf8.count <= 64,
                  label == label.trimmingCharacters(in: .whitespacesAndNewlines),
                  !label.unicodeScalars.contains(where: CharacterSet.controlCharacters.union(.newlines).contains),
                  let data = item["points"] as? [JSON], (1...32).contains(data.count) else { throw Invalid.mark }
            let points = try data.map { json -> CGPoint in
                guard json.count == 2 else { throw Invalid.mark }
                let x = try integer(json["x"]), y = try integer(json["y"])
                guard id != 0 || (x < 1000 && y < 1000) else { throw Invalid.mark }
                return CGPoint(x: x, y: y)
            }
            switch kind {
            case .flash:
                guard points.count == 1 else { throw Invalid.mark }
            case .label:
                guard points.count == 1, !label.isEmpty else { throw Invalid.mark }
            case .ring:
                guard points.count == 2, points[0].x < points[1].x, points[0].y < points[1].y else { throw Invalid.mark }
            case .arrow, .path:
                guard (kind == .arrow ? points.count == 2 : points.count >= 2),
                      !zip(points, points.dropFirst()).contains(where: { $0.0 == $0.1 }) else { throw Invalid.mark }
            }
            return Mark(kind: kind, points: points, label: label, paint: paint)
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
            return Mark(kind: mark.kind, points: points, label: mark.label, paint: mark.paint)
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
        ink.wantsLayer = true
        panel.contentView = ink
        panel.setFrame(rect, display: false)
        Self.overlay = panel
        panel.observeChanges()
        let animate = !NSWorkspace.shared.accessibilityDisplayShouldReduceMotion
        panel.orderFrontRegardless()
        if animate { ink.pulse() }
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

        func pulse() {
            for mark in marks where mark.kind == .flash {
                let halo = CAShapeLayer()
                halo.bounds = CGRect(x: 0, y: 0, width: 80, height: 80)
                halo.position = mark.points[0]
                halo.path = CGPath(ellipseIn: halo.bounds, transform: nil)
                halo.strokeColor = NSColor(mark.paint.color).cgColor
                halo.fillColor = nil
                halo.lineWidth = 3
                halo.opacity = 0
                layer?.addSublayer(halo)
                let scale = CABasicAnimation(keyPath: "transform.scale")
                scale.fromValue = 0.35
                scale.toValue = 1
                let fade = CABasicAnimation(keyPath: "opacity")
                fade.fromValue = 1
                fade.toValue = 0
                let pulse = CAAnimationGroup()
                pulse.animations = [scale, fade]
                pulse.duration = 0.8
                pulse.repeatCount = 2
                halo.add(pulse, forKey: "pulse")
            }
        }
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
                case .flash:
                    path = NSBezierPath(ovalIn: CGRect(x: p.x - 13, y: p.y - 13, width: 26, height: 26))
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
                NSColor(mark.paint.color).setStroke()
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
        guard JSONSerialization.isValidJSONObject(tool(video: true)), note.frameID == 1, scaled.count == 4,
              scaled[0].points == [CGPoint(x: 80, y: 45), CGPoint(x: 800, y: 450)],
              (try? note.mapped(width: 400, height: 600, size: size)) == nil,
              (try? note.mapped(width: 800, height: 300, size: size)) == nil,
              try parse(input([])).isEmpty else { throw Invalid.mark }
        let pulse: JSON = ["kind":"flash", "points":[["x":999, "y":1]], "label":"", "color":"yellow"]
        let live = try parse(input([pulse], id: 0), video: true)
        guard try live.mapped(width: 1000, height: 1000, size: size).first?.paint.svg == "#FFFF00",
              (try? parse(input([pulse], id: 0))) == nil,
              (try? parse(input([pulse.merging(["points":[["x":1000,"y":0]]]) { _, v in v }], id: 0), video: true)) == nil
        else { throw Invalid.mark }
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
