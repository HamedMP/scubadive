import CoreGraphics
import Foundation

enum LivePlacement: String {
    case notch, menuBar, bubble, appOnly
    static let key = "live.placement"

    func idleControls(hasNotch: Bool) -> (notch: Bool, bubble: Bool, menu: Bool) {
        switch self {
        case .notch: (hasNotch, !hasNotch, !hasNotch)
        case .menuBar: (false, false, true)
        case .bubble: (false, true, false)
        case .appOnly: (false, false, false)
        }
    }
}

/// AppKit supplies both usable menu bar rectangles in global screen coordinates.
struct NotchLayout: Equatable {
    static let wing: CGFloat = 40
    static let controlsHeight: CGFloat = 68
    static let expandedWidth: CGFloat = 368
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
        guard screen.minX + Self.expandedWidth / 2 <= center, screen.maxX - Self.expandedWidth / 2 >= center,
              min(left.width, right.width) >= Self.wing else { return nil }
    }

    func frame(expanded: Bool) -> CGRect {
        let closedWidth = gap + Self.wing * 2
        let w = expanded ? max(Self.expandedWidth, closedWidth) : closedWidth
        let h = height + (expanded ? Self.controlsHeight : 0)
        return CGRect(x: center - w / 2, y: top - h, width: w, height: h)
    }

    func contains(_ point: CGPoint, expanded: Bool) -> Bool {
        let area = frame(expanded: expanded).insetBy(dx: expanded ? -8 : 0, dy: expanded ? -8 : 0)
        // CGRect.contains excludes the upper edge, where the pointer stops.
        return point.y <= top && point.y >= area.minY && point.x >= area.minX && point.x <= area.maxX
    }
}

extension NotchLayout {
    // At a shared boundary prefer the screen whose interior contains the
    // pointer. At an outer edge AppKit can report the exact upper coordinate.
    static func screenIndex(at point: CGPoint, in screens: [CGRect]) -> Int? {
        screens.firstIndex(where: { $0.contains(point) }) ?? screens.firstIndex {
            point.y == $0.maxY && point.x >= $0.minX && point.x < $0.maxX
        }
    }

    static func selfTest() throws {
        struct InvalidGeometry: Error {}
        let laptop = CGRect(x: 0, y: 0, width: 1512, height: 982)
        let side = CGRect(x: -1920, y: -120, width: 1920, height: 1080)
        let above = CGRect(x: 0, y: 982, width: 1920, height: 1080)
        let screens = [laptop, side, above]
        let top = CGPoint(x: side.midX, y: side.maxY)
        for hasNotch in [false, true] {
            guard LivePlacement.notch.idleControls(hasNotch: hasNotch) == (hasNotch, !hasNotch, !hasNotch),
                  LivePlacement.menuBar.idleControls(hasNotch: hasNotch) == (false, false, true),
                  LivePlacement.bubble.idleControls(hasNotch: hasNotch) == (false, true, false),
                  LivePlacement.appOnly.idleControls(hasNotch: hasNotch) == (false, false, false)
            else { throw InvalidGeometry() }
        }
        guard screenIndex(at: top, in: screens) == 1,
              screenIndex(at: CGPoint(x: 0, y: 400), in: screens) == 0,
              screenIndex(at: CGPoint(x: 750, y: 982), in: screens) == 2,
              screenIndex(at: CGPoint(x: -1, y: 1000), in: screens) == nil else { throw InvalidGeometry() }
    }
}
