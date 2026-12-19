import Foundation
import SwiftUI

/// A solid sRGB color, or no paint. SVG exports use only the resolved hex
/// value. Never pass model strings to a browser or CSS interpreter.
struct CanvasPaint: Hashable, Sendable, Decodable {
    let rawValue: String
    private let rgb: UInt32?

    static let ink = CanvasPaint(rawValue: "ink")!
    static let teal = CanvasPaint(rawValue: "teal")!
    static let blue = CanvasPaint(rawValue: "blue")!
    static let amber = CanvasPaint(rawValue: "amber")!
    static let rose = CanvasPaint(rawValue: "rose")!
    static let none = CanvasPaint(rawValue: "none")!
    static let green = CanvasPaint(rawValue: "green")!

    // CSS color names, with the original five Canvas pigments preserved.
    private static let names: [String: UInt32] = [
        "ink": 0x000000, "teal": 0x006B66, "blue": 0x1A5CAD, "amber": 0x9E4F00, "rose": 0xB82957,
        "aliceblue": 0xF0F8FF, "antiquewhite": 0xFAEBD7, "aqua": 0x00FFFF, "aquamarine": 0x7FFFD4,
        "azure": 0xF0FFFF, "beige": 0xF5F5DC, "bisque": 0xFFE4C4, "black": 0x000000,
        "blanchedalmond": 0xFFEBCD, "blueviolet": 0x8A2BE2, "brown": 0xA52A2A, "burlywood": 0xDEB887,
        "cadetblue": 0x5F9EA0, "chartreuse": 0x7FFF00, "chocolate": 0xD2691E, "coral": 0xFF7F50,
        "cornflowerblue": 0x6495ED, "cornsilk": 0xFFF8DC, "crimson": 0xDC143C, "cyan": 0x00FFFF,
        "darkblue": 0x00008B, "darkcyan": 0x008B8B, "darkgoldenrod": 0xB8860B, "darkgray": 0xA9A9A9,
        "darkgreen": 0x006400, "darkgrey": 0xA9A9A9, "darkkhaki": 0xBDB76B, "darkmagenta": 0x8B008B,
        "darkolivegreen": 0x556B2F, "darkorange": 0xFF8C00, "darkorchid": 0x9932CC, "darkred": 0x8B0000,
        "darksalmon": 0xE9967A, "darkseagreen": 0x8FBC8F, "darkslateblue": 0x483D8B,
        "darkslategray": 0x2F4F4F, "darkslategrey": 0x2F4F4F, "darkturquoise": 0x00CED1,
        "darkviolet": 0x9400D3, "deeppink": 0xFF1493, "deepskyblue": 0x00BFFF, "dimgray": 0x696969,
        "dimgrey": 0x696969, "dodgerblue": 0x1E90FF, "firebrick": 0xB22222, "floralwhite": 0xFFFAF0,
        "forestgreen": 0x228B22, "fuchsia": 0xFF00FF, "gainsboro": 0xDCDCDC, "ghostwhite": 0xF8F8FF,
        "gold": 0xFFD700, "goldenrod": 0xDAA520, "gray": 0x808080, "green": 0x008000,
        "greenyellow": 0xADFF2F, "grey": 0x808080, "honeydew": 0xF0FFF0, "hotpink": 0xFF69B4,
        "indianred": 0xCD5C5C, "indigo": 0x4B0082, "ivory": 0xFFFFF0, "khaki": 0xF0E68C,
        "lavender": 0xE6E6FA, "lavenderblush": 0xFFF0F5, "lawngreen": 0x7CFC00, "lemonchiffon": 0xFFFACD,
        "lightblue": 0xADD8E6, "lightcoral": 0xF08080, "lightcyan": 0xE0FFFF,
        "lightgoldenrodyellow": 0xFAFAD2, "lightgray": 0xD3D3D3, "lightgreen": 0x90EE90,
        "lightgrey": 0xD3D3D3, "lightpink": 0xFFB6C1, "lightsalmon": 0xFFA07A,
        "lightseagreen": 0x20B2AA, "lightskyblue": 0x87CEFA, "lightslategray": 0x778899,
        "lightslategrey": 0x778899, "lightsteelblue": 0xB0C4DE, "lightyellow": 0xFFFFE0,
        "lime": 0x00FF00, "limegreen": 0x32CD32, "linen": 0xFAF0E6, "magenta": 0xFF00FF,
        "maroon": 0x800000, "mediumaquamarine": 0x66CDAA, "mediumblue": 0x0000CD,
        "mediumorchid": 0xBA55D3, "mediumpurple": 0x9370DB, "mediumseagreen": 0x3CB371,
        "mediumslateblue": 0x7B68EE, "mediumspringgreen": 0x00FA9A, "mediumturquoise": 0x48D1CC,
        "mediumvioletred": 0xC71585, "midnightblue": 0x191970, "mintcream": 0xF5FFFA,
        "mistyrose": 0xFFE4E1, "moccasin": 0xFFE4B5, "navajowhite": 0xFFDEAD, "navy": 0x000080,
        "oldlace": 0xFDF5E6, "olive": 0x808000, "olivedrab": 0x6B8E23, "orange": 0xFFA500,
        "orangered": 0xFF4500, "orchid": 0xDA70D6, "palegoldenrod": 0xEEE8AA, "palegreen": 0x98FB98,
        "paleturquoise": 0xAFEEEE, "palevioletred": 0xDB7093, "papayawhip": 0xFFEFD5,
        "peachpuff": 0xFFDAB9, "peru": 0xCD853F, "pink": 0xFFC0CB, "plum": 0xDDA0DD,
        "powderblue": 0xB0E0E6, "purple": 0x800080, "rebeccapurple": 0x663399, "red": 0xFF0000,
        "rosybrown": 0xBC8F8F, "royalblue": 0x4169E1, "saddlebrown": 0x8B4513, "salmon": 0xFA8072,
        "sandybrown": 0xF4A460, "seagreen": 0x2E8B57, "seashell": 0xFFF5EE, "sienna": 0xA0522D,
        "silver": 0xC0C0C0, "skyblue": 0x87CEEB, "slateblue": 0x6A5ACD, "slategray": 0x708090,
        "slategrey": 0x708090, "snow": 0xFFFAFA, "springgreen": 0x00FF7F, "steelblue": 0x4682B4,
        "tan": 0xD2B48C, "thistle": 0xD8BFD8, "tomato": 0xFF6347, "turquoise": 0x40E0D0,
        "violet": 0xEE82EE, "wheat": 0xF5DEB3, "white": 0xFFFFFF, "whitesmoke": 0xF5F5F5,
        "yellow": 0xFFFF00, "yellowgreen": 0x9ACD32
    ]

    init?(rawValue: String) {
        guard rawValue.utf8.count <= 24, rawValue.utf8.allSatisfy({ $0 < 128 }) else { return nil }
        let value = rawValue.lowercased()
        if value == "none" {
            rgb = nil
        } else if value.hasPrefix("#") {
            let digits = value.dropFirst()
            guard digits.count == 3 || digits.count == 6, digits.allSatisfy(\.isHexDigit) else { return nil }
            let hex = digits.count == 3 ? String(digits.flatMap { [$0, $0] }) : String(digits)
            guard let parsed = UInt32(hex, radix: 16) else { return nil }
            rgb = parsed
        } else {
            guard let named = Self.names[value] else { return nil }
            rgb = named
        }
        self.rawValue = value
    }

    init(from decoder: Decoder) throws {
        let field = try decoder.singleValueContainer()
        guard let paint = Self(rawValue: try field.decode(String.self)) else {
            throw DecodingError.dataCorruptedError(in: field, debugDescription: "Invalid Canvas color")
        }
        self = paint
    }

    var svg: String { rgb.map { String(format: "#%06X", $0) } ?? "none" }

    var color: Color {
        guard let rgb else { return .clear }
        return Color(.sRGB, red: Double(rgb >> 16) / 255, green: Double((rgb >> 8) & 255) / 255,
                     blue: Double(rgb & 255) / 255)
    }
}

/// A bounded SVG path on the 100 × 60 Canvas. Decode once, then draw from
/// native segments. No XML, external references, styles or script execution.
struct CanvasPath: Hashable, Sendable {
    private enum Segment: Sendable {
        case move(CGPoint), line(CGPoint), quad(CGPoint, CGPoint)
        case cubic(CGPoint, CGPoint, CGPoint), close
    }

    private let segments: [Segment]
    let svg: String

    init?(_ data: String) {
        guard data.utf8.count <= 4096, data.utf8.allSatisfy({ $0 < 128 }) else { return nil }
        var scanner = Scanner(bytes: Array(data.utf8))
        guard let parsed = try? scanner.parse() else { return nil }
        segments = parsed
        // Every byte was consumed by the path grammar. Normalize whitespace
        // for the d attribute, preserving the original decimal precision.
        svg = data.split(whereSeparator: \.isWhitespace).joined(separator: " ")
    }

    static func == (lhs: Self, rhs: Self) -> Bool { lhs.svg == rhs.svg }
    func hash(into hasher: inout Hasher) { hasher.combine(svg) }

    var path: SwiftUI.Path {
        var result = SwiftUI.Path()
        for segment in segments {
            switch segment {
            case .move(let p): result.move(to: p)
            case .line(let p): result.addLine(to: p)
            case .quad(let control, let p): result.addQuadCurve(to: p, control: control)
            case .cubic(let a, let b, let p): result.addCurve(to: p, control1: a, control2: b)
            case .close: result.closeSubpath()
            }
        }
        return result
    }

    private struct Scanner {
        enum Invalid: Error { case path }
        let bytes: [UInt8]
        var index = 0
        var commaAllowed = false

        var next: UInt8? { index < bytes.count ? bytes[index] : nil }

        mutating func spaces() {
            while let b = next, b == 32 || b == 9 || b == 10 || b == 13 { index += 1 }
        }

        mutating func digits() {
            while let b = next, (48...57).contains(b) { index += 1 }
        }

        mutating func number() throws -> CGFloat {
            spaces()
            if commaAllowed && next == 44 {
                index += 1
                spaces()
            }
            let start = index
            if next == 43 || next == 45 { index += 1 }
            digits()
            if next == 46 {
                index += 1
                digits()
            }
            guard index > start, let value = Double(String(decoding: bytes[start..<index], as: UTF8.self)),
                  value.isFinite else { throw Invalid.path }
            commaAllowed = true
            return CGFloat(value)
        }

        mutating func point(from origin: CGPoint, control: Bool = false) throws -> CGPoint {
            let x = try number() + origin.x
            let y = try number() + origin.y
            if control {
                guard (-200...300).contains(x), (-120...180).contains(y) else { throw Invalid.path }
            } else {
                guard (0...100).contains(x), (0...60).contains(y) else { throw Invalid.path }
            }
            return CGPoint(x: x, y: y)
        }

        mutating func parse() throws -> [Segment] {
            var segments: [Segment] = []
            var current = CGPoint.zero
            var start = CGPoint.zero
            var command = ""
            var relative = false
            var drew = false
            while true {
                spaces()
                guard let b = next else { break }
                guard segments.count < 256 else { throw Invalid.path }
                let token = Character(UnicodeScalar(b))
                if token.isLetter {
                    command = token.uppercased()
                    relative = token.isLowercase
                    commaAllowed = false
                    index += 1
                }
                guard !segments.isEmpty || command == "M" else { throw Invalid.path }
                // All controls in a relative curve share the segment's origin.
                let origin = relative ? current : CGPoint.zero
                switch command {
                case "M":
                    current = try point(from: origin)
                    start = current
                    segments.append(.move(current))
                    command = "L" // Subsequent coordinate pairs are lines.
                    continue
                case "L":
                    current = try point(from: origin)
                    segments.append(.line(current))
                case "H":
                    let x = try number() + origin.x
                    guard (0...100).contains(x) else { throw Invalid.path }
                    current.x = x
                    segments.append(.line(current))
                case "V":
                    let y = try number() + origin.y
                    guard (0...60).contains(y) else { throw Invalid.path }
                    current.y = y
                    segments.append(.line(current))
                case "Q":
                    let control = try point(from: origin, control: true)
                    current = try point(from: origin)
                    segments.append(.quad(control, current))
                case "C":
                    let first = try point(from: origin, control: true)
                    let second = try point(from: origin, control: true)
                    current = try point(from: origin)
                    segments.append(.cubic(first, second, current))
                case "Z":
                    current = start
                    segments.append(.close)
                    command = ""
                    continue
                default: throw Invalid.path
                }
                drew = true
            }
            guard drew else { throw Invalid.path }
            return segments
        }
    }
}
