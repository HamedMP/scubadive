import Foundation
import ImageIO
import CoreGraphics

@main struct LiveBoardSmoke {
    // Plain swatches exercise the geometry and sampling without any game assets.
    private static func swatches(_ cells: [Int], size: Int, copies: Int = 1) -> CGImage {
        let w = (size+48)*copies, h = size+90
        let ctx = CGContext(data: nil, width: w, height: h, bitsPerComponent: 8, bytesPerRow: w*4,
                            space: CGColorSpace(name: CGColorSpace.sRGB)!,
                            bitmapInfo: CGImageAlphaInfo.noneSkipLast.rawValue)!
        ctx.translateBy(x: 23, y: CGFloat(h-15))
        ctx.scaleBy(x: CGFloat(size)/492, y: -CGFloat(size)/492)
        for _ in 0..<copies {
            ctx.setFillColor(red: 0.60, green: 0.54, blue: 0.47, alpha: 1)
            ctx.fill(CGRect(x: 0, y: 0, width: 492, height: 492))
            for (i, cell) in cells.enumerated() {
                switch cell {
                case 0: ctx.setFillColor(red: 0.73, green: 0.68, blue: 0.60, alpha: 1)
                case 2: ctx.setFillColor(red: 0.93, green: 0.89, blue: 0.86, alpha: 1)
                case 4: ctx.setFillColor(red: 0.91, green: 0.85, blue: 0.73, alpha: 1)
                default: ctx.setFillColor(red: 0, green: 0, blue: 1, alpha: 1)
                }
                ctx.fill(CGRect(x: 12+120*(i%4), y: 12+120*(i/4), width: 108, height: 108))
            }
            ctx.translateBy(x: 492 + 48*492/CGFloat(size), y: 0)
        }
        return ctx.makeImage()!
    }

    static func main() {
        let first = [0,0,0,0, 0,0,0,0, 2,0,0,2, 0,0,4,4]
        let later = [0,0,0,0, 4,0,0,4, 2,16,0,0, 8,2,4,0]
        let last = [0,2,0,0, 2,8,8,0, 4,16,2,4, 4,8,16,16]
        for size in [181, 244, 375, 492, 1152] {
            precondition(LiveBoard.read(swatches(first, size: size)) == first)
        }
        var unknown = first
        unknown[10] = -1
        precondition(LiveBoard.read(swatches(unknown, size: 375)) == nil)
        precondition(LiveBoard.read(swatches(first, size: 250, copies: 2)) == nil)
        precondition(LiveBoard.read(swatches(first, size: 70)) == nil)
        let frames = CommandLine.arguments.dropFirst()
        if !frames.isEmpty {
            precondition(frames.count == 3)
            for (path, expected) in zip(frames, [first,later,last]) {
                let file = CGImageSourceCreateWithURL(URL(fileURLWithPath:path) as CFURL, nil)!
                let image = CGImageSourceCreateImageAtIndex(file, 0, nil)!
                let start = ContinuousClock.now
                let read = LiveBoard.read(image)
                print("board", read as Any, start.duration(to: .now))
                precondition(read == expected)
            }
        }
        precondition(LiveBoard.move(first) == "left")
        precondition(LiveBoard.move([2,4,2,4, 4,2,4,2, 2,4,2,4, 4,2,4,2]) == nil)
        precondition(LiveBoard.move([2,4]) == nil)
        precondition(LiveBoard.move([Int](repeating: Int.max, count: 16)) == nil)
        let valid = [0,0,0,0, 0,0,0,2, 4,0,0,0, 8,0,0,0]
        precondition(LiveBoard.follows(valid, after: first, move: "left"))
        precondition(!LiveBoard.follows(valid, after: first, move: "down"))
        precondition(!LiveBoard.follows(first, after: first, move: "left"))
        precondition(!LiveBoard.follows(later, after: first, move: "up"))
        precondition(!LiveBoard.follows(valid, after: first, move: "tab"))
        print("PASS board move and fresh transition checks")
    }
}
