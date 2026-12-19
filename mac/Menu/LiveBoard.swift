import CoreGraphics
import Foundation

/// Local observation of the light, four-by-four play2048.co board. No page
/// scripting, saved pixels or input authority. Unknown layouts fail closed.
enum LiveBoard {
    // sRGB samples. Use the background shade above and below the numbers.
    private static let palette = [
        0xbbaa97, 0xece3da, 0xead8b8, 0xefb17b, 0xf49564, 0xf47d63,
        0xf56442, 0xf1d06e, 0xf4cf60, 0xf7cd51, 0xfbc940, 0xffc526
    ]

    static func read(_ image: CGImage) -> [Int]? {
        let scale = min(1, 960 / Double(max(image.width, image.height)))
        let w = Int(Double(image.width) * scale), h = Int(Double(image.height) * scale)
        guard min(w,h) >= 120,
              let space = CGColorSpace(name: CGColorSpace.sRGB),
              let ctx = CGContext(data: nil, width: w, height: h, bitsPerComponent: 8,
                                  bytesPerRow: w * 4, space: space,
                                  bitmapInfo: CGImageAlphaInfo.noneSkipLast.rawValue),
              let data = ctx.data else { return nil }
        defer { withExtendedLifetime(ctx) {} }
        ctx.draw(image, in: CGRect(x: 0, y: 0, width: w, height: h))
        let p = data.assumingMemoryBound(to: UInt8.self)
        func rim(_ x: Int, _ y: Int) -> Bool {
            let i = (y*w+x)*4
            return abs(Int(p[i])-152) < 14 && abs(Int(p[i+1])-137) < 14 && abs(Int(p[i+2])-121) < 14
        }
        func tile(_ x: Int, _ y: Int) -> Int? {
            let i = (y*w+x)*4
            var best = 22*22, value: Int?
            for (index, color) in palette.enumerated() {
                let r = Int(p[i]) - (color >> 16)
                let g = Int(p[i+1]) - ((color >> 8) & 255)
                let b = Int(p[i+2]) - (color & 255)
                let error = r*r + g*g + b*b
                if error < best {
                    best = error
                    value = index == 0 ? 0 : 1 << index
                }
            }
            return value
        }
        // Scan the uninterrupted left rim. Rounded corners shorten its
        // visible run. Probe possible square sizes against the other edges.
        var result: [Int]?, origin: CGPoint?
        for x in stride(from: 0, through: w-120, by: 2) {
            var start = 0
            for y in 0...h where y == h || !rim(x, y) {
                let length = y-start, cy = (start+y)/2
                defer { start = y+1 }
                guard length >= 110 else { continue }
                sizes: for side in stride(from: length-3, through: min(length*111/100, w-x), by: 1) {
                    let top = cy - side/2
                    guard top >= 0, top+side <= h else { continue }
                    var edges = 0
                    for j in 0..<4 {
                        let d = (66 + 120*j)*side/492
                        if rim(x+side-1, top+d) { edges += 1 }
                        if rim(x+d, top) { edges += 1 }
                        if rim(x+d, top+side-1) { edges += 1 }
                    }
                    guard edges >= 10 else { continue sizes }
                    // Tiles can briefly swell across some gutters during a merge.
                    var gutters = 0
                    for j in 0..<4 {
                        let d = (66 + 120*j)*side/492
                        for k in 1...3 {
                            let g = (6 + 120*k)*side/492
                            if rim(x+g, top+d) { gutters += 1 }
                            if rim(x+d, top+g) { gutters += 1 }
                        }
                    }
                    guard gutters >= 12 else { continue sizes }
                    var cells = [Int]()
                    for i in 0..<16 {
                        let cx = x + (66 + 120*(i%4))*side/492
                        let row = top + (66 + 120*(i/4))*side/492
                        let d = side*34/492
                        guard let a = tile(cx-d, row-d), tile(cx+d, row-d) == a,
                              tile(cx-d, row+d) == a, tile(cx+d, row+d) == a else { continue sizes }
                        cells.append(a)
                    }
                    guard cells.filter({ $0 != 0 }).count >= 2 else { continue sizes }
                    if let origin, (abs(Int(origin.x)-x) > side/16 || abs(Int(origin.y)-cy) > side/16 || result != cells) {
                        return nil
                    }
                    origin = CGPoint(x: x, y: cy)
                    result = cells
                    break
                }
            }
        }
        return result
    }

    private static let arrows = ["down", "left", "right", "up"]

    /// Project only the deterministic part of a move, so a stale frame,
    /// intervening move or partial transition cannot authorize another key.
    private static func projected(_ board: [Int], _ arrow: String) -> [Int]? {
        guard arrows.contains(arrow), board.count == 16,
              board.allSatisfy({ $0 == 0 || (2...1024).contains($0) && $0.nonzeroBitCount == 1 }) else { return nil }
        var result = [Int](repeating: 0, count: 16)
        for line in 0..<4 {
            func index(_ n: Int) -> Int {
                let offset = arrow == "down" || arrow == "right" ? 3-n : n
                return arrow == "left" || arrow == "right" ? 4*line+offset : 4*offset+line
            }
            var count = 0, pending = 0
            for n in 0..<4 {
                let tile = board[index(n)]
                if tile == 0 { continue }
                if tile == pending {
                    result[index(count-1)] *= 2
                    pending = 0
                } else {
                    result[index(count)] = tile
                    count += 1
                    pending = tile
                }
            }
        }
        return result == board ? nil : result
    }

    static func follows(_ next: [Int], after previous: [Int], move: String) -> Bool {
        guard next.count == 16, let expected = projected(previous, move) else { return false }
        var added = false
        for i in next.indices where next[i] != expected[i] {
            guard !added, expected[i] == 0, next[i] == 2 || next[i] == 4 else { return false }
            added = true
        }
        return added
    }

    static func move(_ board: [Int]) -> String? {
        // Keep space available and large tiles together near the lower left.
        let weights = [0,1,2,3,7,6,5,4,8,9,10,11,15,14,13,12]
        var best = Int.min, choice: String?
        for arrow in arrows {
            guard let cells = projected(board, arrow) else { continue }
            let score = cells.indices.reduce(0) { $0 + (cells[$1] == 0 ? 40 : weights[$1] * cells[$1]) }
            if score > best { best = score; choice = arrow }
        }
        return choice
    }
}
