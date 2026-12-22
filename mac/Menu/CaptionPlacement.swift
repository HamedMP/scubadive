import AppKit
import CoreVideo

/// Contrast density in the already shared NV12 stream. Keep only a coarse grid,
/// never retain a screen buffer or compete with the action frame requester.
struct CaptionSpace {
    static let columns = 32, rows = 20
    private var cells = [Int](repeating: 0, count: columns * rows)

    init?(_ pixels: CVPixelBuffer) {
        guard CVPixelBufferGetPlaneCount(pixels) == 2,
              CVPixelBufferLockBaseAddress(pixels, .readOnly) == kCVReturnSuccess else { return nil }
        defer { CVPixelBufferUnlockBaseAddress(pixels, .readOnly) }
        guard let base = CVPixelBufferGetBaseAddressOfPlane(pixels, 0) else { return nil }
        let bytes = base.assumingMemoryBound(to: UInt8.self)
        let w = CVPixelBufferGetWidthOfPlane(pixels, 0), h = CVPixelBufferGetHeightOfPlane(pixels, 0)
        let stride = CVPixelBufferGetBytesPerRowOfPlane(pixels, 0)
        for row in Swift.stride(from: 2, to: h, by: 4) {
            for col in Swift.stride(from: 2, to: w, by: 4) {
                let i = row * stride + col
                let luma = Int(bytes[i])
                let edge = max(abs(luma - Int(bytes[i - 2])), abs(luma - Int(bytes[i - 2 * stride])))
                if edge > 14 {
                    cells[(row * Self.rows / h) * Self.columns + col * Self.columns / w] += 1
                }
            }
        }
    }

    private func cost(_ rect: CGRect, on screen: CGRect) -> CGFloat {
        let dx = screen.width / CGFloat(Self.columns), dy = screen.height / CGFloat(Self.rows)
        let left = max(0, Int((rect.minX - screen.minX) / dx))
        let right = min(Self.columns, Int(ceil((rect.maxX - screen.minX) / dx)))
        let top = max(0, Int((screen.maxY - rect.maxY) / dy))
        let bottom = min(Self.rows, Int(ceil((screen.maxY - rect.minY) / dy)))
        var total = 0
        for y in top..<bottom {
            for x in left..<right { total += min(32, cells[y * Self.columns + x]) }
        }
        return CGFloat(total)
    }

    /// Without video, window geometry can identify gaps without reading pixels.
    static func windows(primaryTop: CGFloat) -> [CGRect] {
        let list = CGWindowListCopyWindowInfo([.optionOnScreenOnly, .excludeDesktopElements], kCGNullWindowID)
        return (list as? [[String: Any]] ?? []).compactMap { item in
            guard item[kCGWindowLayer as String] as? Int == 0,
                  item[kCGWindowOwnerPID as String] as? Int != Int(getpid()),
                  let bounds = item[kCGWindowBounds as String] as? NSDictionary,
                  let rect = CGRect(dictionaryRepresentation: bounds) else { return nil }
            return CGRect(x: rect.minX, y: primaryTop - rect.maxY, width: rect.width, height: rect.height)
        }
    }

    static func choose(preferred: CGRect, area: CGRect, screen: CGRect, pointer: CGPoint,
                       grid: Self?, windows: [CGRect]) -> CGRect {
        let dx = max(0, area.width - preferred.width), dy = max(0, area.height - preferred.height)
        var best = preferred, lowest = CGFloat.infinity
        for row in 0...8 {
            for col in 0...12 {
                let r = CGRect(x: area.minX + (dx * CGFloat(col) / 12).rounded(.down),
                               y: area.minY + (dy * CGFloat(8 - row) / 8).rounded(.down),
                               width: preferred.width, height: preferred.height)
                let density = grid?.cost(r, on: screen) ?? windows.reduce(CGFloat.zero) {
                    let overlap = $1.intersection(r)
                    return $0 + overlap.width * overlap.height / 100
                }
                let nearPointer = r.insetBy(dx: -36, dy: -36).contains(pointer)
                let distance = hypot(r.midX - preferred.midX, r.midY - preferred.midY)
                let score = density + (nearPointer ? 10000 : 0) + distance / 80
                if score < lowest { best = r; lowest = score }
            }
        }
        return best
    }
}
