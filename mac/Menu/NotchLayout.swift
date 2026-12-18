import Foundation

/// AppKit supplies both usable menu bar rectangles in global screen coordinates.
struct NotchLayout: Equatable {
    let center: CGFloat
    let top: CGFloat
    let gap: CGFloat
    let height: CGFloat

    init?(screen: CGRect, inset: CGFloat, left: CGRect?, right: CGRect?) {
        guard inset >= 24, let left, let right, right.minX > left.maxX else { return nil }
        center = (left.maxX + right.minX) / 2
        top = screen.maxY
        gap = right.minX - left.maxX
        height = inset
        guard screen.minX + 207 <= center, screen.maxX - 207 >= center,
              min(left.width, right.width) >= 48 else { return nil }
    }

    func frame(expanded: Bool) -> CGRect {
        let w = expanded ? max(414, gap + 96) : gap + 96
        let h = height + (expanded ? 85 : 0)
        return CGRect(x: center - w / 2, y: top - h, width: w, height: h)
    }

    func contains(_ point: CGPoint, expanded: Bool) -> Bool {
        let area = frame(expanded: expanded).insetBy(dx: expanded ? -8 : 0, dy: expanded ? -8 : 0)
        // CGRect.contains excludes the upper edge, where the pointer stops.
        return point.y <= top && point.y >= area.minY && point.x >= area.minX && point.x <= area.maxX
    }
}
