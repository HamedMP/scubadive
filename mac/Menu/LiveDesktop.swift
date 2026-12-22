import AppKit
import Carbon.HIToolbox
import ScreenCaptureKit
import QuartzCore

/// One screenshot authorizes coordinate mapping for at most one approved batch.
/// The caller presents preview(_:) and retains the same actions for execute(_:).
@MainActor final class LiveDesktop {
    // Emit only fixed stage names and monotonic elapsed times. The desktop
    // also runs outside calls, where no history sink is installed.
    var diagnostic: ((String) -> Void)?
    private func elapsed(_ stage: String, since start: ContinuousClock.Instant) {
        let d = start.duration(to: .now).components
        diagnostic?("\(stage) · \(d.seconds * 1000 + d.attoseconds / 1_000_000_000_000_000) ms")
    }

    private struct Failure: LocalizedError {
        let message: String
        init(_ message: String) { self.message = message }
        var errorDescription: String? { message }
    }

    private struct Desktop: Equatable {
        let display: CGDirectDisplayID
        let bounds: CGRect
        let pixelsWide: Int
        let pixelsHigh: Int
        let front: pid_t

        func appKitPoint(_ target: CGPoint) -> CGPoint {
            // Quartz starts at the top left of the primary display. AppKit
            // uses the bottom left, also in points, even on Retina displays.
            CGPoint(x: target.x, y: bounds.height - target.y)
        }
    }

    private enum PointerSpeed: String {
        case slow, normal, fast

        static var selected: Self {
            Self(rawValue: UserDefaults.standard.string(forKey: "livePointerSpeed") ?? "") ?? .normal
        }

        // Keep speed independent from double-click timing and the 20s safety deadline.
        var glide: TimeInterval {
            switch self { case .slow: return 0.46; case .normal: return 0.12; case .fast: return 0.055 }
        }
        func approachTime(distance: CGFloat, directDrag: Bool) -> TimeInterval {
            let duration = glide * min(1.35, 0.5 + sqrt(distance / 1400))
            guard directDrag, self != .slow else { return duration }
            return min(duration, self == .fast ? 0.045 : 0.08)
        }

        // Pace the entire move, including time spent validating each sample.
        // Preserve the deliberately slower setting and all drawing gestures.
        func dragDuration(steps: Int) -> Duration {
            min(dragStep * steps, .milliseconds(self == .fast ? 80 : 140))
        }

        var hold: TimeInterval {
            switch self { case .slow: return 0.50; case .normal: return 0.34; case .fast: return 0.20 }
        }
        var dragStep: Duration {
            switch self { case .slow: return .milliseconds(15); case .normal: return .milliseconds(10); case .fast: return .milliseconds(6) }
        }
    }

    /// The panel is visual feedback only. Its tip tracks the approved Quartz
    /// location without dragging the system cursor through intermediate apps.
    @MainActor private final class Pointer: NSPanel {
        override var canBecomeKey: Bool { false }
        override var canBecomeMain: Bool { false }
        override func constrainFrameRect(_ frameRect: NSRect, to screen: NSScreen?) -> NSRect { frameRect }

        private let arrow = CAShapeLayer()
        private let halo = CAShapeLayer()
        private let caption = CATextLayer()
        private let chip = CALayer()
        private let hotspot = CGPoint(x: 150, y: 60)
        private final class Ticks: NSObject {
            let frames = AsyncStream<Void>.makeStream(bufferingPolicy: .bufferingNewest(1))
            @objc func tick(_ link: CADisplayLink) { frames.continuation.yield(()) }
        }
        private var position: CGPoint?
        private var dismissal: Task<Void, Never>?
        private var reduced: Bool { NSWorkspace.shared.accessibilityDisplayShouldReduceMotion }
        let speed = PointerSpeed.selected

        static func make() -> Pointer {
            let rect = CGRect(x: 0, y: 0, width: 300, height: 120)
            let panel = Pointer(contentRect: rect, styleMask: [.borderless, .nonactivatingPanel],
                                backing: .buffered, defer: false)
            panel.configure(rect)
            return panel
        }

        private func configure(_ rect: CGRect) {
            animationBehavior = .none
            ignoresMouseEvents = true
            isOpaque = false
            backgroundColor = .clear
            hasShadow = false
            hidesOnDeactivate = false
            isReleasedWhenClosed = false
            isExcludedFromWindowsMenu = true
            sharingType = .readOnly
            level = .statusBar
            collectionBehavior = [.canJoinAllSpaces, .fullScreenAuxiliary, .ignoresCycle, .stationary]
            let view = NSView(frame: rect)
            view.wantsLayer = true
            contentView = view

            CATransaction.begin()
            CATransaction.setDisableActions(true)
            defer { CATransaction.commit() }
            let coral = NSColor(srgbRed: 1, green: 0.44, blue: 0.36, alpha: 1).cgColor
            for shape in [halo, arrow] {
                shape.bounds = CGRect(x: -32, y: -32, width: 64, height: 64)
                shape.position = hotspot
                shape.shadowColor = coral
                shape.shadowOpacity = 0.8
                shape.shadowOffset = .zero
                shape.shadowRadius = 3
                shape.lineJoin = .round
                view.layer?.addSublayer(shape)
            }
            halo.path = CGPath(ellipseIn: CGRect(x: -7, y: -7, width: 14, height: 14), transform: nil)
            halo.fillColor = nil
            halo.strokeColor = coral
            halo.lineWidth = 1.6
            halo.opacity = 0

            // All transforms pivot around the exact approved point.
            let path = CGMutablePath()
            path.move(to: .zero)
            path.addQuadCurve(to: CGPoint(x: 2, y: 0), control: CGPoint(x: 0.5, y: 0.8))
            path.addLine(to: CGPoint(x: 17, y: -7))
            path.addQuadCurve(to: CGPoint(x: 17, y: -10), control: CGPoint(x: 20, y: -8.5))
            path.addLine(to: CGPoint(x: 10, y: -11))
            path.addLine(to: CGPoint(x: 7, y: -18))
            path.addQuadCurve(to: CGPoint(x: 4.5, y: -17.5), control: CGPoint(x: 5.2, y: -20))
            path.closeSubpath()
            arrow.path = path
            arrow.fillColor = coral
            arrow.strokeColor = NSColor(srgbRed: 0.043, green: 0.145, blue: 0.27, alpha: 1).cgColor
            arrow.lineWidth = 1
            arrow.shadowPath = path

            chip.backgroundColor = NSColor(white: 0.055, alpha: 0.97).cgColor
            chip.borderColor = NSColor.white.withAlphaComponent(0.18).cgColor
            chip.borderWidth = 0.6
            chip.cornerRadius = 6
            chip.shadowOpacity = 0.22
            chip.shadowOffset = CGSize(width: 0, height: -2)
            chip.shadowRadius = 4
            caption.foregroundColor = NSColor.white.cgColor
            caption.alignmentMode = .center
            caption.fontSize = 12
            chip.addSublayer(caption)
            view.layer?.addSublayer(chip)
        }

        func setAction(_ action: String) {
            CATransaction.begin()
            CATransaction.setDisableActions(true)
            defer { CATransaction.commit() }
            let font = NSFont.systemFont(ofSize: 12, weight: .medium)
            let width = ceil((action as NSString).size(withAttributes: [.font: font]).width) + 18
            chip.bounds = CGRect(x: 0, y: 0, width: width, height: 24)
            caption.frame = CGRect(x: 0, y: 3, width: width, height: 17)
            caption.font = font
            caption.string = action
        }

        static func labelOrigin(at point: CGPoint, in bounds: CGRect, width: CGFloat) -> CGPoint {
            let x = min(max(bounds.minX + 4, point.x + 12), bounds.maxX - width - 4)
            let y = point.y >= bounds.minY + 50 ? point.y - 46 : point.y + 22
            return CGPoint(x: x, y: y)
        }

        static func glide(from start: CGPoint, to end: CGPoint, fraction: CGFloat) -> CGPoint {
            let t = min(1, max(0, fraction))
            // Minimum-jerk motion starts and lands with zero speed and acceleration.
            let p = t * t * t * (10 + t * (-15 + 6 * t))
            return CGPoint(x: start.x + (end.x - start.x) * p, y: start.y + (end.y - start.y) * p)
        }

        func retireWhenIdle() {
            dismissal?.cancel()
            guard isVisible else { return }
            dismissal = Task { [weak self] in
                do {
                    try await Task.sleep(for: .seconds(1))
                    guard let self else { return }
                    let start = CACurrentMediaTime()
                    while !reduced {
                        try Task.checkCancellation()
                        let t = (CACurrentMediaTime() - start) / 0.18
                        if t >= 1 { break }
                        alphaValue = 1 - t * t * (3 - 2 * t)
                        try await Task.sleep(for: .milliseconds(10))
                    }
                    try Task.checkCancellation()
                    // Retain the tip so the next glide starts at the last target.
                    orderOut(nil)
                    alphaValue = 1
                } catch { return }
            }
        }

        func hide() {
            dismissal?.cancel()
            dismissal = nil
            orderOut(nil)
            alphaValue = 1
            position = nil
            halo.removeAllAnimations()
        }

        static func orientation(at point: CGPoint, in bounds: CGRect) -> CGAffineTransform {
            // Keep the arrow visible when pointing near a screen edge.
            CGAffineTransform(scaleX: point.x > bounds.maxX - 21 ? -1 : 1,
                              y: point.y < bounds.minY + 23 ? -1 : 1)
        }

        func layoutPointer(_ point: CGPoint, in bounds: CGRect) {
            CATransaction.begin()
            CATransaction.setDisableActions(true)
            defer { CATransaction.commit() }
            arrow.setAffineTransform(Self.orientation(at: point, in: bounds))
            let origin = Self.labelOrigin(at: point, in: bounds, width: chip.bounds.width)
            chip.frame.origin = CGPoint(x: hotspot.x + origin.x - point.x, y: hotspot.y + origin.y - point.y)
            caption.contentsScale = backingScaleFactor
        }

        func place(_ point: CGPoint, in bounds: CGRect) {
            setFrameOrigin(CGPoint(x: point.x - hotspot.x, y: point.y - hotspot.y))
            layoutPointer(point, in: bounds)
            if !isVisible { orderFrontRegardless() }
            position = point
        }

        func approach(_ point: CGPoint, in bounds: CGRect, directDrag: Bool = false, validate: () throws -> Void = {}) async throws {
            try Task.checkCancellation()
            dismissal?.cancel()
            dismissal = nil
            alphaValue = 1
            let previous = position ?? CGPoint(x: bounds.midX, y: bounds.maxY - 44)
            let start = bounds.contains(previous) ? previous : CGPoint(x: bounds.midX, y: bounds.midY)
            let dx = point.x - start.x, dy = point.y - start.y
            let distance = hypot(dx, dy)
            if !reduced, distance > 1, let screen = NSScreen.screens.first(where: { $0.frame.contains(start) }) {
                let duration = speed.approachTime(distance: distance, directDrag: directDrag)
                let ticks = Ticks()
                let link = screen.displayLink(target: ticks, selector: #selector(Ticks.tick(_:)))
                let begin = CACurrentMediaTime()
                // If a display sleeps or disconnects, don't strand a pending action.
                let timeout = Task {
                    do { try await Task.sleep(for: .seconds(duration)) } catch { return }
                    ticks.frames.continuation.finish()
                }
                defer {
                    timeout.cancel()
                    link.invalidate()
                    ticks.frames.continuation.finish()
                }
                link.add(to: .main, forMode: .common)
                for await _ in ticks.frames.stream {
                    try Task.checkCancellation()
                    try validate()
                    let t = (CACurrentMediaTime() - begin) / duration
                    if t >= 1 { break }
                    place(Self.glide(from: start, to: point, fraction: t), in: bounds)
                }
            }
            try Task.checkCancellation()
            try validate()
            place(point, in: bounds)
        }

        // The visual overlay sits directly over the hit point. Mouse event
        // transparency alone doesn't guarantee an unobstructed AX hit test.
        func withoutOverlay<T>(_ read: () throws -> T) rethrows -> T {
            guard isVisible else { return try read() }
            orderOut(nil)
            defer { orderFrontRegardless() }
            return try read()
        }

        func pulse() {
            let fade = CABasicAnimation(keyPath: "opacity")
            fade.fromValue = 1
            fade.toValue = reduced ? 1 : 0
            fade.duration = speed.hold
            halo.add(fade, forKey: "flash")
            guard !reduced else { return }
            let ripple = CABasicAnimation(keyPath: "transform.scale")
            ripple.fromValue = 0.45
            ripple.toValue = 1.8
            ripple.duration = fade.duration
            ripple.timingFunction = CAMediaTimingFunction(name: .easeOut)
            halo.add(ripple, forKey: "ripple")
        }
    }

    private static var previewing = false

    /// Settings demo. No capture, accessibility access or event dispatch.
    static func previewPointer() async {
        let start = NSEvent.mouseLocation
        guard !previewing, !Task.isCancelled,
              let bounds = NSScreen.screens.first(where: { $0.frame.contains(start) })?.frame else { return }
        previewing = true
        let cursor = Pointer.make()
        defer { cursor.hide(); previewing = false }
        let target = CGPoint(x: start.x + (start.x > bounds.midX ? -180 : 180),
                             y: start.y + (start.y > bounds.midY ? -95 : 95))
        do {
            cursor.setAction("Pointer preview")
            try await cursor.approach(target, in: bounds)
            cursor.pulse()
            cursor.retireWhenIdle()
            try await Task.sleep(for: .seconds(1.3))
        } catch { return }
    }

    struct Takeover: Error {}

    // Raised only before input begins. Never retry an uncertain mouse-down,
    // keystroke or AX operation under this classification.
    struct TargetChanged: LocalizedError {
        let reason: String
        var errorDescription: String? { "The action target changed. Request a fresh view." }
    }

    // Keep only timing and a revision. No key values, mouse coordinates or
    // window contents are recorded by the monitor.
    struct Activity {
        private(set) var revision: UInt64 = 0
        private var resumeAt: ContinuousClock.Instant = .now

        mutating func record(source: pid_t, motionOnly: Bool = false, now: ContinuousClock.Instant = .now) {
            guard source != getpid() else { return }
            revision &+= 1
            // Motion yields immediately, but don't prolong a handoff for a
            // full typing interval. Never shorten an existing click/key hold.
            resumeAt = max(resumeAt, now.advanced(by: .milliseconds(motionOnly ? 450 : 1400)))
        }

        func waiting(at now: ContinuousClock.Instant, buttons: Int) -> Bool {
            buttons != 0 || now < resumeAt
        }
    }

    var onInteraction: (() -> Void)?
    private var monitor: Any?
    private var localMotionMonitor: Any?
    private(set) var activity = Activity()
    var userBusy: Bool {
        activity.waiting(at: .now, buttons: monitor == nil ? 0 : NSEvent.pressedMouseButtons)
    }
    var interrupted: Bool { frame.map { $0.revision != activity.revision } ?? false }

    func watchInput(includeMotion: Bool = false, _ yieldControl: @escaping @MainActor () -> Void) {
        guard monitor == nil else { return }
        // Global monitors exclude interactions with Scubadive's own UI,
        // including the user accepting or declining an action.
        var mask: NSEvent.EventTypeMask = [.leftMouseDown, .rightMouseDown, .otherMouseDown,
            .leftMouseUp, .rightMouseUp, .otherMouseUp, .leftMouseDragged, .rightMouseDragged,
            .otherMouseDragged, .scrollWheel, .keyDown]
        // In review modes the user needs to move to the approval card.
        // In Hands-free, even movement without a button yields the desktop.
        let observe: (NSEvent) -> Void = { [weak self] event in
            MainActor.assumeIsolated {
                guard let self, self.monitor != nil else { return }
                let pid = pid_t(truncatingIfNeeded: event.cgEvent?.getIntegerValueField(.eventSourceUnixProcessID) ?? 0)
                guard pid != getpid() else { return }
                self.activity.record(source: pid, motionOnly: event.type == .mouseMoved)
                if event.type != .mouseMoved { self.onInteraction?() }
                if self.pointer?.isVisible == true { self.pointer?.hide() }
                yieldControl()
            }
        }
        if includeMotion { mask.insert(.mouseMoved) }
        monitor = NSEvent.addGlobalMonitorForEvents(matching: mask, handler: observe)
        if includeMotion {
            localMotionMonitor = NSEvent.addLocalMonitorForEvents(matching: .mouseMoved) { event in
                observe(event)
                return event
            }
        }
    }

    private struct Frame {
        let desktop: Desktop
        let width: Int
        let height: Int
        let taken: ContinuousClock.Instant
        var revision: UInt64 = 0
        var videoHover: CGPoint?
        var expires: ContinuousClock.Instant { taken.advanced(by: .seconds(20)) }

        func relative(_ point: CGPoint) -> CGPoint {
            let rect = desktop.bounds
            return CGPoint(x: (point.x - rect.minX) / rect.width,
                           y: (point.y - rect.minY) / rect.height)
        }

        func location(_ x: Int, _ y: Int) -> CGPoint {
            let rect = desktop.bounds
            return CGPoint(x: rect.minX + CGFloat(x) * rect.width / CGFloat(width),
                           y: rect.minY + CGFloat(y) * rect.height / CGFloat(height))
        }
    }

    struct Preview {
        let image: NSImage
        let points: [CGPoint?]
        let labels: String
        let expires: ContinuousClock.Instant

        // Label the frozen model image. Coordinates arrive from the upper left,
        // whereas AppKit's bitmap context starts at the lower left.
        @MainActor func markedJPEG() -> Data? {
            guard let cg = image.cgImage(forProposedRect: nil, context: nil, hints: nil),
                  let canvas = NSBitmapImageRep(bitmapDataPlanes: nil, pixelsWide: cg.width,
                      pixelsHigh: cg.height, bitsPerSample: 8, samplesPerPixel: 4, hasAlpha: true,
                      isPlanar: false, colorSpaceName: .deviceRGB, bytesPerRow: 0, bitsPerPixel: 0),
                  let context = NSGraphicsContext(bitmapImageRep: canvas) else { return nil }
            NSGraphicsContext.saveGraphicsState()
            NSGraphicsContext.current = context
            let bounds = CGRect(x: 0, y: 0, width: cg.width, height: cg.height)
            context.cgContext.draw(cg, in: bounds)
            for (index, point) in points.enumerated() {
                guard let point else { continue }
                let x = point.x * bounds.width, y = (1 - point.y) * bounds.height
                let ring = NSBezierPath(ovalIn: CGRect(x:x-9, y:y-9, width:18, height:18))
                NSColor.white.setStroke()
                ring.lineWidth = 6
                ring.stroke()
                NSColor.systemRed.setStroke()
                ring.lineWidth = 3
                ring.stroke()
                let label = NSAttributedString(string: String(index + 1), attributes: [
                    .foregroundColor: NSColor.white, .font: NSFont.boldSystemFont(ofSize: 16)])
                let cx = x + (x > bounds.width - 36 ? -18 : 18)
                let cy = y + (y > bounds.height - 36 ? -18 : 18)
                NSColor.systemRed.setFill()
                NSBezierPath(ovalIn: CGRect(x:cx-13, y:cy-13, width:26, height:26)).fill()
                label.draw(at: CGPoint(x:cx-label.size().width/2, y:cy-label.size().height/2))
            }
            NSGraphicsContext.restoreGraphicsState()
            return canvas.representation(using: .jpeg, properties: [.compressionFactor: 0.8])
        }
    }

    private var pointer: Pointer?
    private var handsFreeTargets: [Target]?
    private var jpeg: Data?
    private var frame: Frame?
    var expires: ContinuousClock.Instant? { frame?.expires }
    var pixelSize: (width: Int, height: Int)? { frame.map { ($0.width, $0.height) } }

    func discard() {
        handsFreeTargets = nil
        frame = nil
        jpeg = nil
    }

    // A snapshot expires after one batch. The visual pointer belongs to the call.
    func endSession() {
        diagnostic = nil
        onInteraction = nil
        if let monitor { NSEvent.removeMonitor(monitor) }
        monitor = nil
        if let localMotionMonitor { NSEvent.removeMonitor(localMotionMonitor) }
        localMotionMonitor = nil
        discard()
        pointer?.hide()
        pointer = nil
    }

    private var busy = false

    private static func desktop() throws -> Desktop {
        let id = CGMainDisplayID()
        guard let session = CGSessionCopyCurrentDictionary() as? [String: Any],
              session[kCGSessionOnConsoleKey] as? Bool == true,
              session["CGSSessionScreenIsLocked"] as? Bool != true,
              CGDisplayIsActive(id) != 0, CGDisplayIsAsleep(id) == 0,
              let app = NSWorkspace.shared.frontmostApplication, !app.isTerminated else {
            throw Failure("Unlock your Mac and return to the active desktop.")
        }
        return Desktop(display: id, bounds: CGDisplayBounds(id),
                       pixelsWide: CGDisplayPixelsWide(id), pixelsHigh: CGDisplayPixelsHigh(id),
                       front: app.processIdentifier)
    }

    // Bound the encoded tool result so the base64 event fits the WebRTC data channel.
    private static func compress(_ image: CGImage, limit: Int, compact: Bool = false) -> Data? {
        let rep = NSBitmapImageRep(cgImage: image)
        // Keep text sharp on simple screens. Avoid saturating the ordered
        // channel with high-entropy video frames before response.create.
        let qualities = compact ? [0.60, 0.38, 0.24] : [0.72, 0.48, 0.30, 0.16]
        for quality in qualities {
            if let jpeg = rep.representation(using: .jpeg, properties: [.compressionFactor: quality]),
               jpeg.count <= limit { return jpeg }
        }
        return nil
    }

    func screenshot(jpegLimit: Int, forVideo: Bool = false, compact: Bool = false,
                    streamFrame: (@MainActor (CGDirectDisplayID) async throws -> CGImage?)? = nil) async throws -> Data {
        guard !busy else { throw Failure("The desktop is busy.") }
        busy = true
        defer { busy = false }
        discard()
        try Task.checkCancellation()
        guard CGPreflightScreenCaptureAccess() else {
            throw Failure("Allow Screen Recording for Scubadive in System Settings.")
        }
        let revision = activity.revision
        let before = try Self.desktop()
        let taken = ContinuousClock.now
        let image: CGImage
        if !forVideo, let streamFrame, let fresh = try await streamFrame(before.display) {
            image = fresh
            elapsed("Fresh stream frame", since: taken)
        } else {
            try Task.checkCancellation()
            image = try await Self.captureDisplay(before.display, forVideo: forVideo)
            if !forVideo { elapsed("Display capture", since: taken) }
        }
        try Task.checkCancellation()
        let encoding = ContinuousClock.now
        let (scaled, jpeg) = try Self.encodeFrame(image, jpegLimit: jpegLimit, compact: compact && !forVideo)
        if !forVideo { elapsed("Frame encoding", since: encoding) }
        let after = try Self.desktop()
        if forVideo, after.display == before.display { return jpeg }
        guard forVideo || revision == activity.revision else { throw Takeover() }
        guard after == before else {
            throw Failure("The active app or display changed. Request a new screenshot.")
        }
        let snapshot = Frame(desktop: before, width: scaled.width, height: scaled.height, taken: taken, revision: revision)
        guard snapshot.expires > .now else { throw Failure("Screen capture timed out.") }
        frame = snapshot
        self.jpeg = jpeg
        return jpeg
    }

    private static func encodeFrame(_ image: CGImage, jpegLimit: Int, compact: Bool) throws -> (CGImage, Data) {
        var scaled = image
        while true {
            try Task.checkCancellation()
            // One downscale at most for the fast path. If it still exceeds
            // the soft budget, retain detail up to the transport limit.
            let fast = compact && scaled.width >= 800
            let limit = fast ? min(jpegLimit, 52 * 1024) : jpegLimit
            let encoded = Self.compress(scaled, limit: limit, compact: fast)
            let fallback = fast && (scaled.width * 3 / 4 < 800 || scaled.width < image.width)
            if let jpeg = encoded ?? (fallback ? Self.compress(scaled, limit: jpegLimit) : nil) {
                return (scaled, jpeg)
            }
            let width = scaled.width * 3 / 4
            let height = scaled.height * 3 / 4
            guard width >= 240, height >= 160,
                  let context = CGContext(data: nil, width: width, height: height, bitsPerComponent: 8,
                                          bytesPerRow: 0, space: CGColorSpaceCreateDeviceRGB(),
                                          bitmapInfo: CGImageAlphaInfo.noneSkipLast.rawValue)
            else { throw Failure("The screenshot exceeds the connection’s size limit.") }
            context.interpolationQuality = .high
            context.draw(image, in: CGRect(x: 0, y: 0, width: width, height: height))
            guard let next = context.makeImage() else { throw Failure("Couldn’t resize the screenshot.") }
            scaled = next
        }
    }

    private static func captureDisplay(_ id: CGDirectDisplayID, forVideo: Bool) async throws -> CGImage {
        let content = try await SCShareableContent.excludingDesktopWindows(false, onScreenWindowsOnly: true)
        guard let display = content.displays.first(where: { $0.displayID == id }),
              display.width > 0, display.height > 0 else { throw Failure("Primary display unavailable.") }
        let filter = try ScreenPrivacy.current.filter(content, display: display, excluding: getpid())
        let config = SCStreamConfiguration()
        config.width = min(forVideo ? 1152 : 1440, display.width)
        config.height = max(1, config.width * display.height / display.width)
        config.showsCursor = true
        try Task.checkCancellation()
        return try await SCScreenshotManager.captureImage(contentFilter: filter, configuration: config)
    }

    private enum Input {
        case capture
        case click(CGMouseButton, Int)
        case move
        case hover
        case drag([CGPoint], CGMouseButton)
        case scroll(Int32, Int32)
        case key(CGKeyCode)
        case text(String)
    }

    private struct Command {
        let input: Input
        let label: String
        let point: CGPoint?
        let flags: CGEventFlags

        var straightDrag = false

        var plainArrow: Bool {
            guard case .key(let code) = input, flags.isEmpty else { return false }
            return [kVK_LeftArrow, kVK_RightArrow, kVK_DownArrow, kVK_UpArrow].contains(Int(code))
        }
    }

    // Physical macOS virtual key codes, using US keyboard labels for shortcuts.
    private static let codes: [String: CGKeyCode] = [
        "a":0, "s":1, "d":2, "f":3, "h":4, "g":5, "z":6, "x":7, "c":8, "v":9,
        "b":11, "q":12, "w":13, "e":14, "r":15, "y":16, "t":17, "1":18, "2":19,
        "3":20, "4":21, "6":22, "5":23, "=":24, "9":25, "7":26, "-":27, "8":28,
        "0":29, "]":30, "o":31, "u":32, "[":33, "i":34, "p":35, "enter":36,
        "l":37, "j":38, "'":39, "k":40, ";":41, "\\":42, ",":43, "/":44, "n":45,
        "m":46, ".":47, "tab":48, "space":49, "`":50, "backspace":51, "escape":53,
        "keypaddecimal":65, "keypadmultiply":67, "keypadplus":69, "clear":71,
        "keypaddivide":75, "keypadenter":76, "keypadminus":78, "keypadequals":81,
        "keypad0":82, "keypad1":83, "keypad2":84, "keypad3":85, "keypad4":86,
        "keypad5":87, "keypad6":88, "keypad7":89, "keypad8":91, "keypad9":92,
        "f1":122, "f2":120, "f3":99, "f4":118, "f5":96, "f6":97, "f7":98,
        "f8":100, "f9":101, "f10":109, "f11":103, "f12":111, "f13":105,
        "f14":107, "f15":113, "f16":106, "f17":64, "f18":79, "f19":80, "f20":90,
        "help":114, "home":115, "pageup":116, "delete":117, "end":119, "pagedown":121,
        "left":123, "right":124, "down":125, "up":126
    ]
    private static let keyAliases = [
        "arrow left":"left", "arrow right":"right", "arrow down":"down", "arrow up":"up",
        "left arrow":"left", "right arrow":"right", "down arrow":"down", "up arrow":"up",
        "arrowleft":"left", "arrowright":"right", "arrowdown":"down", "arrowup":"up",
        "return":"enter", "esc":"escape", " ":"space", "spacebar":"space", "space bar":"space",
        "forwarddelete":"delete", "del":"delete", "page up":"pageup", "page down":"pagedown",
        "pgup":"pageup", "pgdn":"pagedown", "plus":"+", "minus":"-", "equal":"=", "equals":"=",
        "comma":",", "period":".", "slash":"/", "backslash":"\\", "semicolon":";", "quote":"'",
        "leftbracket":"[", "rightbracket":"]", "bracketleft":"[", "bracketright":"]",
        "grave":"`", "backtick":"`", "↑":"up", "↓":"down", "←":"left", "→":"right",
        "↩":"enter", "⌫":"backspace", "⌦":"delete", "⇥":"tab", "␣":"space"
    ]
    private static func keyName(_ input: String) -> String {
        let lower = input == " " ? input : input.lowercased().trimmingCharacters(in: .whitespaces)
        if let key = keyAliases[lower] { return key }
        guard lower.contains("arrow") else { return lower }
        let alias = lower.replacingOccurrences(of: "_", with: " ").replacingOccurrences(of: "-", with: " ")
        return keyAliases[alias] ?? lower
    }

    static func plainArrow(_ action: [String: Any]) -> Bool {
        guard action.count == 2, action["type"] as? String == "keypress",
              let keys = action["keys"] as? [String], keys.count == 1, keys[0].utf8.count <= 16 else { return false }
        return ["left", "right", "up", "down"].contains(keyName(keys[0]))
    }

    private static let shifted = [
        "~":"`", "!":"1", "@":"2", "#":"3", "$":"4", "%":"5", "^":"6", "&":"7",
        "*":"8", "(":"9", ")":"0", "_":"-", "+":"=", "{":"[", "}":"]", "|":"\\",
        ":":";", "\"":"'", "<":",", ">":".", "?":"/"
    ]

    // Accept both ["cmd", "k"] and common chord spellings such as ["⌘K"]
    // and ["Command + Shift + K"]. A chord always contains one ordinary key.
    private static func expandedKeys(_ keys: [String]) -> [String] {
        guard keys.count == 1, var chord = keys.first, chord.utf8.count <= 64 else { return keys }
        var result = [String]()
        while let first = chord.first, "⌘⌥⌃⇧".contains(first) {
            result.append(String(chord.removeFirst()))
        }
        // Spoken chords can arrive as "command-option-down" or "cmd opt arrow down".
        if !chord.contains("+") {
            while let separator = chord.firstIndex(where: { $0 == "-" || $0 == " " }),
                  ["command","cmd","control","ctrl","option","opt","alt","shift","fn","meta","super"].contains(chord[..<separator].lowercased()) {
                result.append(String(chord[..<separator]))
                chord = String(chord[chord.index(after: separator)...]).trimmingCharacters(in: .whitespaces)
            }
        }
        if chord.count > 1, chord.contains("+") {
            let plus = chord.hasSuffix("++")
            if plus { chord.removeLast(2) }
            result += chord.components(separatedBy: "+").map { $0.trimmingCharacters(in: .whitespaces) }
            if plus { result.append("+") }
        } else if !chord.isEmpty { result.append(chord) }
        return result
    }

    // Only the Spotlight and application switcher chords use session events.
    // Even browser tab switches remain bound to the captured foreground PID.
    private static func sessionShortcut(_ code: CGKeyCode, _ flags: CGEventFlags) -> Bool {
        if code == CGKeyCode(kVK_Space) { return flags == .maskCommand }
        return code == CGKeyCode(kVK_Tab) && (flags == .maskCommand || flags == [.maskCommand,.maskShift])
    }

    private static func browserTab(_ code: CGKeyCode, _ flags: CGEventFlags) -> Bool {
        if code == CGKeyCode(kVK_Tab) { return flags == .maskControl || flags == [.maskControl,.maskShift] }
        if flags == [.maskCommand,.maskAlternate] { return code == codes["up"] || code == codes["down"] }
        return flags == [.maskCommand,.maskShift] && (code == codes["["] || code == codes["]"])
    }

    // Reuse the event parser for frame-free tab navigation. A malformed
    // chord or any extra field must never enter the direct dispatch path.
    static func tabKey(_ action: [String: Any]) -> Bool {
        guard action["type"] as? String == "keypress",
              let command = try? parse([action], frame: nil, inspectKey: true).first,
              case .key(let code) = command.input else { return false }
        return browserTab(code, command.flags)
    }

    private static func parse(_ actions: [[String: Any]], frame: Frame?, inspectKey: Bool = false) throws -> [Command] {
        let invalid = Failure("Unsupported or invalid desktop action. Request a smaller, supported batch.")
        guard (1...8).contains(actions.count) else { throw invalid }
        var textBytes = 0, dragSteps = 0, dragPoints = 0
        return try actions.map { action in
            guard let kind = action["type"] as? String, kind.utf8.count <= 16 else { throw invalid }
            func fields(_ names: String...) throws {
                guard action.keys.allSatisfy({ $0 == "type" || names.contains($0) }) else { throw invalid }
            }
            if kind == "screenshot" {
                try fields()
                return Command(input: .capture, label: "Capture primary screen", point: nil, flags: [])
            }
            guard frame != nil || (inspectKey && kind == "keypress") else { throw Failure("Request a screenshot before sending input.") }
            func number(_ key: String, _ range: ClosedRange<Int>, in source: [String: Any]? = nil) throws -> Int {
                guard let value = (source ?? action)[key] as? NSNumber, CFGetTypeID(value) != CFBooleanGetTypeID(),
                      let n = Int(exactly: value.doubleValue), range.contains(n) else { throw invalid }
                return n
            }
            var flags = CGEventFlags()
            var labels = [String]()
            var key: (String, CGKeyCode)?
            if let raw = action["keys"], !(raw is NSNull) {
                guard let names = raw as? [String], names.count <= 5 else { throw invalid }
                let keys = kind == "keypress" ? expandedKeys(names) : names
                guard keys.count <= 5 else { throw invalid }
                for name in keys {
                    guard name.utf8.count <= 16 else { throw invalid }
                    let lower = name.lowercased()
                    let flag: CGEventFlags
                    let label: String
                    switch lower {
                    case "cmd", "command", "meta", "super", "⌘": flag = .maskCommand; label = "Command"
                    case "ctrl", "control", "⌃": flag = .maskControl; label = "Control"
                    case "alt", "option", "opt", "⌥": flag = .maskAlternate; label = "Option"
                    case "shift", "⇧": flag = .maskShift; label = "Shift"
                    case "fn", "function": flag = .maskSecondaryFn; label = "Fn"
                    default:
                        let symbol = keyName(lower)
                        let normalized = shifted[symbol] ?? symbol
                        guard kind == "keypress", key == nil, let code = codes[normalized] else { throw invalid }
                        if shifted[symbol] != nil, !flags.contains(.maskShift) {
                            flags.insert(.maskShift)
                            labels.append("Shift")
                        }
                        key = (normalized, code)
                        continue
                    }
                    guard !flags.contains(flag) else { throw invalid }
                    flags.insert(flag)
                    labels.append(label)
                }
            }
            let prefix = labels.map { $0 + " + " }.joined()
            if kind == "keypress" {
                try fields("keys")
                guard let key else { throw invalid }
                if key.1 == codes["escape"], flags.contains([.maskCommand, .maskAlternate]) {
                    throw Failure("Force Quit is unavailable.")
                }
                let global = sessionShortcut(key.1, flags)
                guard !global || actions.count == 1 else { throw invalid }
                return Command(input: .key(key.1), label: "Press " + prefix + key.0 + (global ? " (system shortcut)" : ""),
                               point: nil, flags: flags)
            }
            guard let frame else { throw invalid }
            if kind == "type" {
                try fields("text")
                guard let text = action["text"] as? String, !text.isEmpty,
                      text.utf8.count <= 512 - textBytes,
                      !text.unicodeScalars.contains(where: {
                          CharacterSet.controlCharacters.contains($0) || CharacterSet.newlines.contains($0)
                      }) else { throw invalid }
                textBytes += text.utf8.count
                return Command(input: .text(text), label: "Type " + text.debugDescription,
                               point: nil, flags: [])
            }
            if kind == "drag" || kind == "middle_drag" {
                try fields("path", "keys")
                guard let path = action["path"] as? [[String: Any]],
                      (2...64).contains(path.count), dragPoints + path.count <= 64 else { throw invalid }
                dragPoints += path.count
                var points: [CGPoint] = []
                var coordinates: [String] = []
                for item in path {
                    guard item.count == 2 else { throw invalid }
                    let x = try number("x", 0...(frame.width - 1), in: item)
                    let y = try number("y", 0...(frame.height - 1), in: item)
                    let target = frame.location(x, y)
                    coordinates.append("(\(x), \(y))")
                    if let start = points.last {
                        let dx = target.x - start.x, dy = target.y - start.y
                        let steps = Int(ceil(hypot(dx, dy) / 8))
                        guard steps > 0, dragSteps + steps <= 512 else { throw invalid }
                        dragSteps += steps
                        for step in 1..<steps {
                            let t = CGFloat(step) / CGFloat(steps)
                            points.append(CGPoint(x: start.x + t * dx, y: start.y + t * dy))
                        }
                    }
                    points.append(target)
                }
                let middle = kind == "middle_drag"
                return Command(input: .drag(points, middle ? .center : .left),
                               label: prefix + (middle ? "Middle drag " : "Left drag ") + coordinates.joined(separator: " → "),
                               point: points.first, flags: flags, straightDrag: path.count == 2)
            }
            let x = try number("x", 0...(frame.width - 1))
            let y = try number("y", 0...(frame.height - 1))
            let input: Input
            let label: String
            switch kind {
            case "click":
                try fields("x", "y", "button", "keys")
                guard let button = action["button"] as? String, ["left", "right"].contains(button) else { throw invalid }
                input = .click(button == "left" ? .left : .right, 1)
                label = button.capitalized + " click"
            case "double_click":
                try fields("x", "y", "keys")
                input = .click(.left, 2)
                label = "Double click"
            case "hover":
                try fields("x", "y")
                guard actions.count == 1 else { throw invalid }
                // The final video sample can be several points short of a display edge.
                var point = frame.location(x, y)
                if x == frame.width - 1 { point.x = frame.desktop.bounds.maxX - 1 }
                if y == frame.height - 1 { point.y = frame.desktop.bounds.maxY - 1 }
                return Command(input: .hover, label: "Hover at (\(x), \(y))", point: point, flags: [])
            case "move", "point_visual":
                try fields("x", "y", "keys")
                input = .move
                label = "Move pointer"
            case "scroll":
                try fields("x", "y", "keys", "scroll_x", "scroll_y")
                let dx = try number("scroll_x", -3000...3000)
                let dy = try number("scroll_y", -3000...3000)
                input = .scroll(Int32(dx), Int32(dy))
                label = "Scroll x \(dx), y \(dy) px"
            default: throw invalid
            }
            return Command(input: input, label: prefix + label + " at (\(x), \(y))",
                           point: frame.location(x, y), flags: flags)
        }
    }

    private static func numbered(_ commands: [Command]) -> String {
        commands.enumerated().map { "\($0.offset + 1). " + $0.element.label }.joined(separator: "\n")
    }

    // Bake the approved trajectory into the frozen image for both Mac and
    // iPhone. The existing numbered marker denotes the start, the ring the end.
    private static func markDrags(_ commands: [Command], frame: Frame, image: NSImage) throws -> NSImage {
        let paths = commands.compactMap { command -> [CGPoint]? in
            if case .drag(let points, _) = command.input { return points }
            return nil
        }
        guard !paths.isEmpty else { return image }
        let failure = Failure("Couldn’t draw the drag path for approval.")
        guard let cg = image.cgImage(forProposedRect: nil, context: nil, hints: nil),
              let ctx = CGContext(data: nil, width: cg.width, height: cg.height, bitsPerComponent: 8,
                                  bytesPerRow: 0, space: CGColorSpaceCreateDeviceRGB(),
                                  bitmapInfo: CGImageAlphaInfo.noneSkipLast.rawValue) else { throw failure }
        let bounds = CGRect(x: 0, y: 0, width: cg.width, height: cg.height)
        ctx.draw(cg, in: bounds)
        ctx.setLineJoin(.round)
        for path in paths {
            let line = path.map { point -> CGPoint in
                let p = frame.relative(point)
                return CGPoint(x: p.x * bounds.width, y: (1 - p.y) * bounds.height)
            }
            guard let end = line.last else { throw failure }
            for (color, width) in [(NSColor.white, CGFloat(7)), (NSColor.systemRed, CGFloat(3))] {
                ctx.setStrokeColor(color.cgColor)
                ctx.setLineWidth(width)
                ctx.addLines(between: line)
                ctx.strokePath()
                ctx.strokeEllipse(in: CGRect(x: end.x - 8, y: end.y - 8, width: 16, height: 16))
            }
        }
        guard let result = ctx.makeImage() else { throw failure }
        return NSImage(cgImage: result, size: image.size)
    }

    func preview(_ actions: [[String: Any]]) throws -> Preview? {
        let commands = try Self.parse(actions, frame: frame)
        guard actions.contains(where: { $0["type"] as? String != "screenshot" }) else { return nil }
        guard let frame, frame.expires > .now, let jpeg, let image = NSImage(data: jpeg) else {
            discard()
            throw Failure("The screenshot expired. Request a new screenshot.")
        }
        self.jpeg = nil
        return Preview(image: try Self.markDrags(commands, frame: frame, image: image),
                       points: commands.map { $0.point.map(frame.relative) },
                       labels: Self.numbered(commands), expires: frame.expires)
    }

    private func check(_ frame: Frame) throws {
        guard frame.revision == activity.revision else { throw Takeover() }
        try Task.checkCancellation()
        guard !ScreenPrivacy.current.blocked(NSRunningApplication(processIdentifier: frame.desktop.front)?.bundleIdentifier)
        else { throw Failure("This app is hidden from Live. No input sent.") }
        guard !IsSecureEventInputEnabled() else { throw Failure("Leave secure input before continuing.") }
        guard frame.expires > .now else { throw Failure("The screen view expired. Refresh the view.") }
        guard try Self.desktop() == frame.desktop else { throw Failure("The foreground app or display changed. Check the current target.") }
        guard frame.desktop.front != getpid(), NSApp.keyWindow == nil else {
            throw Failure("Scubadive has keyboard focus. Activate the intended app first.")
        }
        guard AXIsProcessTrusted(), CGPreflightScreenCaptureAccess() else {
            throw Failure("Allow Accessibility and Screen Recording for Scubadive in System Settings.")
        }
    }

    func draw(_ note: LiveAnnotation) throws {
        guard let frame, jpeg != nil, !busy else { throw Failure("No current snapshot.") }
        try check(frame)
        try note.draw(width: frame.width, height: frame.height)
    }

    func execute(_ actions: [[String: Any]], localDirections: Bool = false) async throws {
        guard !busy else { throw Failure("The desktop is busy.") }
        let commands = try Self.parse(actions, frame: frame)
        guard let current = frame else { return } // Screenshot only, captured by the caller.
        let targets = handsFreeTargets
        discard()
        if let point = current.videoHover {
            guard commands.count == 1, case .hover = commands[0].input, commands[0].point == point
            else { throw Failure("The hover target changed.") }
        }
        if let targets { try Self.validateBindings(targets, commands) }
        busy = true
        defer { busy = false }
        for (index, command) in commands.enumerated() {
            if case .capture = command.input { continue }
            try check(current)
            try await post(command, frame: current, target: targets?[index])
            switch command.input {
            case .capture, .move, .hover: break
            default: onInteraction?()
            }
            // The halo animates independently. Only pace intermediate events.
            if index < commands.count - 1 {
                try await Task.sleep(for: .milliseconds(command.plainArrow ? (localDirections ? 55 : 85) : 100))
            }
        }
    }

    // Scubadive's cursor is a panel. Only the verified foreground window
    // receives pointer events. Never post mouse input to the system or move
    // the user's pointer back after the fact.
    @MainActor private struct PointerWindow {
        let pid: pid_t
        let number: Int
        let bounds: CGRect
        let screenHeight: CGFloat

        static func resolve(_ point: CGPoint, desktop: Desktop) throws -> Self {
            let number = NSWindow.windowNumber(at: desktop.appKitPoint(point), belowWindowWithWindowNumber: 0)
            guard let id = CGWindowID(exactly: number), id != kCGNullWindowID,
                  let list = CGWindowListCopyWindowInfo(.optionIncludingWindow, id) as? [[String: Any]],
                  let row = list.first,
                  let result = bind(row, number: number, at: point, desktop: desktop) else {
                throw Failure("No active app window at that point. Use a keyboard shortcut or focus the target app.")
            }
            return result
        }

        static func bind(_ row: [String: Any], number: Int, at point: CGPoint, desktop: Desktop) -> Self? {
            guard number > 0, desktop.front > 0, desktop.front != getpid(),
                  row[kCGWindowNumber as String] as? Int == number,
                  row[kCGWindowOwnerPID as String] as? pid_t == desktop.front,
                  row[kCGWindowIsOnscreen as String] as? Bool == true,
                  let rect = row[kCGWindowBounds as String] as? [String: Any],
                  let bounds = CGRect(dictionaryRepresentation: rect as CFDictionary),
                  bounds.contains(point) else { return nil }
            return Self(pid: desktop.front, number: number, bounds: bounds, screenHeight: desktop.bounds.height)
        }

        // AppKit can't look up another process's NSWindow. Seed the window
        // number and its top-left offset through NSEvent, which flips Y using
        // the primary screen height. Setting cg.location afterwards loses the
        // window-relative position. The receiver flips Y in its own window.
        func addressed(_ source: CGEvent) throws -> CGEvent {
            let point = source.location
            let local = CGPoint(x: point.x - bounds.minX, y: screenHeight - (point.y - bounds.minY))
            let wheel = source.type == .scrollWheel
            let count = Int(source.getIntegerValueField(.mouseEventClickState))
            guard let type = NSEvent.EventType(rawValue: UInt(source.type.rawValue)),
                  let event = NSEvent.mouseEvent(with: wheel ? .mouseMoved : type, location: local,
                      modifierFlags: [], timestamp: ProcessInfo.processInfo.systemUptime, windowNumber: number,
                      context: nil, eventNumber: count, clickCount: count, pressure: 0)?.cgEvent else {
                throw Failure("Couldn’t address the app window.")
            }
            event.flags = source.flags
            if wheel {
                event.type = .scrollWheel
                for key in [CGEventField.scrollWheelEventIsContinuous, .scrollWheelEventDeltaAxis1,
                            .scrollWheelEventDeltaAxis2, .scrollWheelEventPointDeltaAxis1, .scrollWheelEventPointDeltaAxis2,
                            .scrollWheelEventFixedPtDeltaAxis1, .scrollWheelEventFixedPtDeltaAxis2] {
                    event.setIntegerValueField(key, value: source.getIntegerValueField(key))
                }
            } else {
                event.setIntegerValueField(.mouseEventButtonNumber, value: source.getIntegerValueField(.mouseEventButtonNumber))
            }
            event.setIntegerValueField(.mouseEventWindowUnderMousePointer, value: Int64(number))
            event.setIntegerValueField(.mouseEventWindowUnderMousePointerThatCanHandleThisEvent, value: Int64(number))
            return event
        }
    }

    private enum Route: Equatable {
        case application(pid_t), session, mouse
    }

    // Both halves of a press use the exact approved modifiers. Construct both
    // before delivering either, with no suspension between down and up.
    private static func emitPress(_ command: Command, pid: pid_t, sessionAuthorized: Bool,
                                  held: CGEventFlags, secure: Bool,
                                  to sink: (CGEvent, Route) -> Void) throws {
        let failure = Failure("Couldn’t create a desktop input event.")
        switch command.input {
        case .hover:
            guard !secure, held.intersection([.maskCommand, .maskControl, .maskAlternate, .maskShift, .maskSecondaryFn]).isEmpty
            else { throw Takeover() }
            guard let point = command.point,
                  let event = CGEvent(mouseEventSource: nil, mouseType: .mouseMoved,
                                      mouseCursorPosition: point, mouseButton: .left) else { throw failure }
            event.flags = []
            sink(event, .mouse)
        case .key(let code):
            var route = Route.application(pid)
            if sessionShortcut(code, command.flags) {
                let modifiers: CGEventFlags = [.maskCommand, .maskControl, .maskAlternate, .maskShift, .maskSecondaryFn]
                guard sessionAuthorized, !secure, held.intersection(modifiers).isEmpty else {
                    throw Failure("Release the modifier keys and leave secure input before trying the system shortcut.")
                }
                route = .session
            }
            guard let down = CGEvent(keyboardEventSource: nil, virtualKey: code, keyDown: true),
                  let up = CGEvent(keyboardEventSource: nil, virtualKey: code, keyDown: false) else { throw failure }
            if route == .session, code == CGKeyCode(kVK_Tab) {
                // macOS commits the app selection on Command release. Emit
                // a balanced pair even if the foreground app changes on Tab.
                let modifier = CGKeyCode(kVK_Command)
                guard let begin = CGEvent(keyboardEventSource: nil, virtualKey: modifier, keyDown: true),
                      let end = CGEvent(keyboardEventSource: nil, virtualKey: modifier, keyDown: false) else { throw failure }
                begin.type = .flagsChanged
                end.type = .flagsChanged
                begin.flags = .maskCommand
                end.flags = []
                down.flags = command.flags
                up.flags = command.flags
                for event in [begin, down, up, end] { sink(event, route) }
                return
            }
            for event in [down, up] {
                event.flags = command.flags
                sink(event, route)
            }
        case .scroll(let x, let y):
            guard let point = command.point,
                  let event = CGEvent(scrollWheelEvent2Source: nil, units: .pixel,
                                      wheelCount: 2, wheel1: -y, wheel2: -x, wheel3: 0) else { throw failure }
            event.flags = command.flags
            event.location = point
            sink(event, .mouse)
        case .click(let button, let count):
            guard let point = command.point else { throw failure }
            for i in 1...count {
                guard let down = CGEvent(mouseEventSource: nil,
                                         mouseType: button == .left ? .leftMouseDown : .rightMouseDown,
                                         mouseCursorPosition: point, mouseButton: button),
                      let up = CGEvent(mouseEventSource: nil,
                                       mouseType: button == .left ? .leftMouseUp : .rightMouseUp,
                                       mouseCursorPosition: point, mouseButton: button) else { throw failure }
                for event in [down, up] {
                    event.flags = command.flags
                    event.setIntegerValueField(.mouseEventClickState, value: Int64(i))
                    sink(event, .mouse)
                }
            }
        default: throw failure
        }
    }

    private enum DragPhase { case down, move, up }

    private static func dragEvent(_ phase: DragPhase, button: CGMouseButton, point: CGPoint,
                                  flags: CGEventFlags) throws -> CGEvent {
        let middle = button == .center
        let type: CGEventType
        switch phase {
        case .down: type = middle ? .otherMouseDown : .leftMouseDown
        case .move: type = middle ? .otherMouseDragged : .leftMouseDragged
        case .up: type = middle ? .otherMouseUp : .leftMouseUp
        }
        guard let event = CGEvent(mouseEventSource: nil, mouseType: type,
                                  mouseCursorPosition: point, mouseButton: button)
        else { throw Failure("Couldn’t create a drag event.") }
        event.flags = flags
        return event
    }

    private func post(_ command: Command, frame: Frame, target: Target?) async throws {
        let failure = Failure("Couldn’t create a desktop input event.")
        func verify() throws {
            guard let target else { return }
            let live = target.document != nil || target.info.playback || target.videoNavigation
            func revalidate() throws {
                guard let current = Self.resolve(command, frame: frame, liveVideo: live)
                else { throw TargetChanged(reason: "unresolved") }
                guard CFEqual(current.window, target.window) else { throw TargetChanged(reason: "window") }
                guard CFEqual(current.element, target.element) else { throw TargetChanged(reason: "element") }
                guard current.document == target.document else { throw TargetChanged(reason: "document or destination") }
                guard current.info == target.info, current.videoNavigation == target.videoNavigation
                else { throw TargetChanged(reason: "control") }
            }
            if let pointer, command.point != nil {
                try pointer.withoutOverlay(revalidate)
            } else {
                try revalidate()
            }
            try check(frame)
        }
        func press(in window: PointerWindow? = nil) throws {
            // A reviewed command or a revalidated local Hands-free target.
            // Global shortcuts must still pass the secure input and held-key checks.
            let authorized = target.map { Self.permits(command, on: $0.info) } ?? true
            var events: [(CGEvent, Route)] = []
            try Self.emitPress(command, pid: frame.desktop.front, sessionAuthorized: authorized,
                               held: CGEventSource.flagsState(.combinedSessionState), secure: IsSecureEventInputEnabled()) {
                events.append(($0, $1))
            }
            if let window {
                guard events.allSatisfy({ $0.1 == .mouse }) else { throw failure }
                let addressed = try events.map { try window.addressed($0.0) }
                for event in addressed { event.postToPid(window.pid) }
                diagnostic?("Pointer · app window")
                return
            }
            for (event, route) in events {
                switch route {
                case .application(let pid): event.postToPid(pid)
                case .session: event.post(tap: .cgSessionEventTap)
                case .mouse: throw failure
                }
            }
        }
        switch command.input {
        case .capture: return
        case .key:
            try verify()
            try press()
        case .text(let text):
            if let target {
                try verify()
                guard AXUIElementSetAttributeValue(target.element, kAXSelectedTextAttribute as CFString,
                                                   text as CFString) == .success else {
                    throw Failure("Text insertion unverified. Check the field before trying again.")
                }
                return
            }
            for character in text {
                try check(frame)
                guard let down = CGEvent(keyboardEventSource: nil, virtualKey: 0, keyDown: true),
                      let up = CGEvent(keyboardEventSource: nil, virtualKey: 0, keyDown: false) else { throw failure }
                let units = Array(String(character).utf16)
                for event in [down, up] {
                    event.flags = []
                    event.keyboardSetUnicodeString(stringLength: units.count, unicodeString: units)
                    event.postToPid(frame.desktop.front)
                }
                try await Task.sleep(for: .milliseconds(5))
            }
        case .move, .hover, .click, .scroll, .drag:
            guard let point = command.point else { throw failure }
            // Own windows are absent from the model's screenshot. A four-point
            // margin covers the gaps between consecutive eight-point samples.
            func checkTarget(_ target: CGPoint, margin: CGFloat = 0) throws {
                let local = frame.desktop.appKitPoint(target)
                guard !NSApp.windows.contains(where: {
                    $0.isVisible && !$0.ignoresMouseEvents && $0.frame.insetBy(dx: -margin, dy: -margin).contains(local)
                }) else { throw Failure("Move the Scubadive window away from the target first.") }
            }
            try checkTarget(point)
            let cursor = pointer ?? Pointer.make()
            pointer = cursor
            // Use local action names only. Never echo a request, typed text or a window title.
            switch command.input {
            case .drag: cursor.setAction(target?.info.windowOrigin == nil ? "Dragging" : "Moving window")
            case .hover: cursor.setAction("Hover")
            case .click(_, 2): cursor.setAction("Double click")
            case .click(.right, _): cursor.setAction("Right click")
            case .click: cursor.setAction("Click")
            case .scroll(_, let y): cursor.setAction(y == 0 ? "Scrolling" : y > 0 ? "Scroll down" : "Scroll up")
            default: cursor.setAction("Pointing")
            }
            defer { cursor.retireWhenIdle() }
            let directDrag = command.straightDrag && target?.document != nil
            let glide = ContinuousClock.now
            try await cursor.approach(frame.desktop.appKitPoint(point), in: frame.desktop.bounds, directDrag: directDrag) {
                guard frame.revision == activity.revision else { throw Takeover() }
            }
            elapsed("Pointer approach", since: glide)
            // Revalidate after the visual glide, before dispatching any input.
            try check(frame)
            try checkTarget(point)
            try verify()
            func destination() throws -> PointerWindow {
                let window = try cursor.withoutOverlay { try PointerWindow.resolve(point, desktop: frame.desktop) }
                try check(frame)
                return window
            }
            switch command.input {
            case .drag(let points, let button):
                for target in points { try checkTarget(target, margin: 4) }
                let down = try Self.dragEvent(.down, button: button, point: point, flags: command.flags)
                let up = try Self.dragEvent(.up, button: button, point: point, flags: command.flags)
                try check(frame)
                guard !CGEventSource.buttonState(.combinedSessionState, button: .left),
                      !CGEventSource.buttonState(.combinedSessionState, button: .center),
                      !CGEventSource.buttonState(.combinedSessionState, button: .right) else {
                    throw Failure("Release the mouse button before dragging.")
                }
                if button == .left, let target, let origin = target.info.windowOrigin, let end = points.last {
                    // Follow the drag visually, then move the verified window directly.
                    // Never replay an uncertain AX operation as a physical drag.
                    cursor.pulse()
                    for step in points.dropFirst() {
                        try await Task.sleep(for: cursor.speed.dragStep)
                        try check(frame)
                        cursor.place(frame.desktop.appKitPoint(step), in: frame.desktop.bounds)
                    }
                    try verify()
                    try checkTarget(end, margin: 4)
                    var destination = CGPoint(x: origin.x + end.x - point.x, y: origin.y + end.y - point.y)
                    guard !CGEventSource.buttonState(.combinedSessionState, button: .left),
                          let position = AXValueCreate(.cgPoint, &destination),
                          AXUIElementSetAttributeValue(target.window, kAXPositionAttribute as CFString, position) == .success
                    else { throw Failure("Couldn’t verify the window move. Check its position.") }
                    cursor.pulse()
                    return
                }
                let window = try destination()
                var release = try window.addressed(up)
                try window.addressed(down).postToPid(window.pid)
                diagnostic?("Drag · app window")
                cursor.pulse()
                // Cancellation, expiry or focus loss must release at the last
                // checked position, never jump ahead to the intended drop.
                defer { release.postToPid(window.pid) }
                let start = ContinuousClock.now
                let steps = points.count - 1
                let duration = cursor.speed.dragDuration(steps: steps)
                for (index, target) in points.dropFirst().enumerated() {
                    if directDrag && cursor.speed != .slow {
                        try await Task.sleep(until: start + duration * (index + 1) / steps, clock: .continuous)
                    } else {
                        try await Task.sleep(for: cursor.speed.dragStep)
                    }
                    try check(frame)
                    try checkTarget(target, margin: 4)
                    let drag = try Self.dragEvent(.move, button: button, point: target, flags: command.flags)
                    up.location = target
                    let move = try window.addressed(drag)
                    release = try window.addressed(up)
                    move.postToPid(window.pid)
                    cursor.place(frame.desktop.appKitPoint(target), in: frame.desktop.bounds)
                }
                cursor.pulse()
            case .click(_, let count):
                if let target, count == 1, target.canPress {
                    cursor.pulse()
                    guard AXUIElementPerformAction(target.element, kAXPressAction as CFString) == .success else {
                        throw Failure("Couldn’t verify the click. Check the target before trying again.")
                    }
                    return
                }
                try press(in: destination())
                cursor.pulse()
            case .hover:
                guard NSEvent.pressedMouseButtons == 0 else { throw Takeover() }
                try press(in: destination())
            case .move: break // The overlay moved. Leave the user’s pointer alone.
            case .scroll:
                try press(in: destination())
                cursor.pulse()
            default: break
            }
        }
    }

    // A caller can explicitly request arrow keys on the focused web page.
    // Only the foreground AX web surface can supply this keyboard-only target.
    // Coordinates and arbitrary shortcuts always need the numbered screenshot.
    enum ArrowBlock: String {
        case focus = "no verified game focus"
        case dialog = "game dialog open"
        case control = "game control has focus"
        case inactive = "desktop unavailable"
        case changed = "focus changed"
    }

    private(set) var arrowBlock: ArrowBlock?

    struct GameFocus {
        fileprivate let window: AXUIElement
        fileprivate let surface: AXUIElement
        fileprivate let page: URL
        fileprivate let display: CGDirectDisplayID
    }

    // Only the light board on this origin is calibrated for local play.
    // The title alone never authorizes an autonomous sequence.
    func gameFocus() -> GameFocus? {
        var result: GameFocus?
        let probe: [[String: Any]] = [["type": "keypress", "keys": ["left"]]]
        _ = prepareWebArrows(probe, gamePage: { _, url in
            url.scheme == "https" && ["play2048.co", "www.play2048.co"].contains(url.host?.lowercased() ?? "")
        }, validateOnly: true, onFocus: { result = $0 })
        return result
    }

    func gameImage(_ focus: GameFocus, stream: (@MainActor (CGDirectDisplayID) async throws -> CGImage?)?) async throws -> CGImage {
        try Task.checkCancellation()
        if let frame = try await stream?(focus.display) { return frame }
        // A static board may produce no new WebRTC samples. Use the same
        // primary display filter as Live, without encoding or uploading it.
        try Task.checkCancellation()
        guard CGPreflightScreenCaptureAccess(), try Self.desktop().display == focus.display else { throw Takeover() }
        return try await Self.captureDisplay(focus.display, forVideo: true)
    }

    // Bind the sampled video view to this foreground app, display and
    // input revision. A switch, takeover or unrecognized control needs a
    // fresh view before dispatch. No capture or JPEG on this path.
    private var videoView: Frame?
    func beginVideoTurn() {
        videoView = nil
        guard !busy, !userBusy, let current = try? Self.desktop() else { return }
        videoView = Frame(desktop: current, width: 1000, height: 1000, taken: .now, revision: activity.revision)
    }

    static let switchApp: [String: Any] = ["type": "keypress", "keys": ["command", "tab"]]
    static let newNote: [String: Any] = ["type": "keypress", "keys": ["command", "n"]]

    func prepareVideoInput(_ action: [String: Any], notesOnly: Bool = false) -> String? {
        func miss(_ reason: String) -> String? {
            diagnostic?("Video target unavailable · " + reason)
            return nil
        }
        guard !busy else { return miss("desktop busy") }
        guard !userBusy, !interrupted else { return miss("manual input") }
        guard let view = videoView else { return miss("no video binding") }
        guard let command = try? Self.parse([action], frame: view).first else { return miss("invalid or blocked input") }
        guard view.expires > .now else { return miss("expired") }
        guard view.revision == activity.revision else { return miss("input changed") }
        guard (try? check(view)) != nil else { return miss("focus, display or permissions") }
        // A hover may have no AX element. Check the foreground window at dispatch.
        if case .hover = command.input, let point = command.point, !notesOnly {
            videoView = nil
            discard()
            frame = view
            frame?.videoHover = point
            return command.label
        }
        // The previous pointer label can still be floating over the next hit.
        // Use the same unobstructed hit test here and after the glide.
        func hit() -> Target? { Self.resolve(command, frame: view, liveVideo: true) }
        let resolved: Target?
        if let pointer, command.point != nil { resolved = pointer.withoutOverlay(hit) }
        else { resolved = hit() }
        guard let target = resolved,
              !notesOnly || target.info.app == "com.apple.Notes" else { return miss("unresolved AX control") }
        videoView = nil
        discard()
        frame = view
        handsFreeTargets = [target]
        return command.label
    }

    // Resolve “click here” against the actual cursor on the shared display.
    // Keep this separate from model frames. A cancelled phrase cannot replace
    // a pending desktop target. post() rechecks the same AX element and label.
    func pointerClick() -> (@MainActor () -> [String: Any]?)? {
        guard !busy, !userBusy, let point = CGEvent(source: nil)?.location,
              let current = try? Self.desktop(), current.bounds.contains(point) else { return nil }
        let view = Frame(desktop: current, width: current.pixelsWide, height: current.pixelsHigh,
                         taken: .now, revision: activity.revision)
        let fraction = view.relative(point)
        let action: [String: Any] = ["type":"click", "button":"left", "keys":[String](),
            "x":Int(fraction.x * CGFloat(view.width)), "y":Int(fraction.y * CGFloat(view.height))]
        guard (try? check(view)) != nil, let command = try? Self.parse([action], frame: view).first,
              let target = Self.resolve(command, frame: view, liveVideo: true) else { return nil }
        return { [weak self] in
            guard let self, !self.busy, !self.userBusy, CGEvent(source: nil)?.location == point,
                  (try? self.check(view)) != nil else { return nil }
            self.discard()
            self.frame = view
            self.handsFreeTargets = [target]
            return action
        }
    }

    func prepareTab(_ action: [String: Any], in pid: pid_t) -> String? {
        guard !busy, !userBusy, !interrupted, Self.tabKey(action),
              let current = try? Self.desktop(), current.front == pid else { return nil }
        let keyboard = Frame(desktop: current, width: current.pixelsWide, height: current.pixelsHigh,
                             taken: .now, revision: activity.revision)
        guard let command = try? Self.parse([action], frame: keyboard).first, (try? check(keyboard)) != nil,
              let target = Self.resolve(command, frame: keyboard), target.info.browser else { return nil }
        discard()
        frame = keyboard
        handsFreeTargets = [target]
        return command.label
    }

    func prepareWebArrows(_ actions: [[String: Any]],
                          gamePage: ((String, URL) -> Bool)? = nil, validateOnly: Bool = false,
                          matching focus: GameFocus? = nil, onFocus: ((GameFocus) -> Void)? = nil) -> String? {
        // A fresh voice move has its own new focus check. A stale snapshot
        // from before the user took over must not block it after quiet.
        arrowBlock = .inactive
        guard !busy, !userBusy, gamePage != nil || !interrupted,
              let current = try? Self.desktop() else { return nil }
        let keyboard = Frame(desktop: current, width: current.pixelsWide, height: current.pixelsHigh,
                             taken: .now, revision: activity.revision)
        arrowBlock = .changed
        guard let commands = try? Self.parse(actions, frame: keyboard), let first = commands.first,
              commands.allSatisfy({ $0.plainArrow }), (try? check(keyboard)) != nil else { return nil }
        arrowBlock = .focus
        guard let target = Self.resolve(first, frame: keyboard, blocked: { self.arrowBlock = $0 }),
              target.info.browser,
              target.info.arrowSurface, let scheme = target.info.source?.scheme,
              ["https", "http"].contains(scheme) else { return nil }
        if let gamePage {
            var title: CFTypeRef?
            _ = AXUIElementCopyAttributeValue(target.window, kAXTitleAttribute as CFString, &title)
            guard let page = target.info.source, gamePage(title as? String ?? "", page) else { return nil }
        }
        if let focus {
            guard current.display == focus.display, target.info.source == focus.page,
                  CFEqual(target.window, focus.window), CFEqual(target.element, focus.surface) else { return nil }
        }
        if let page = target.info.source {
            onFocus?(GameFocus(window: target.window, surface: target.element, page: page, display: current.display))
        }
        arrowBlock = nil
        if validateOnly { return Self.numbered(commands) }
        discard()
        frame = keyboard
        handsFreeTargets = Self.arrowTargets(commands, on: target)
        return Self.numbered(commands)
    }

    // Called only for a locally enabled session, after preview validated the whole batch.
    // Saved targets are one-shot and tied to the same snapshot as execute().
    func bindBrowserTab(_ actions: [[String: Any]]) throws {
        guard actions.count == 1, Self.tabKey(actions[0]), permitsHandsFree(actions) else {
            discard()
            throw Failure("Focus the browser before switching tabs.")
        }
    }

    func permitsHandsFree(_ actions: [[String: Any]]) -> Bool {
        handsFreeTargets = nil
        guard let frame, jpeg == nil, (try? check(frame)) != nil,
              let commands = try? Self.parse(actions, frame: frame) else { return false }
        if commands.allSatisfy({ $0.plainArrow }), let first = commands.first,
           let target = Self.resolve(first, frame: frame), target.info.arrowSurface {
            // Every step re-resolves the same window and element in post().
            handsFreeTargets = Self.arrowTargets(commands, on: target)
            return true
        }
        var targets = [Target]()
        for (index, command) in commands.enumerated() {
            // A click or keyboard command can change the next target. Require a fresh image.
            if index < commands.count - 1 {
                guard case .move = command.input else { return false }
            }
            guard let target = Self.resolve(command, frame: frame) else { return false }
            targets.append(target)
        }
        handsFreeTargets = targets
        return true
    }

    // The focus binding is shared, but the approved key is different at each
    // position. Keep the sequence immutable between preparation and execution.
    private static func arrowTargets(_ commands: [Command], on target: Target) -> [Target] {
        commands.map { command in
            var step = target
            step.label = command.label
            return step
        }
    }

    private static func validateBindings(_ targets: [Target], _ commands: [Command]) throws {
        guard targets.map(\.label) == commands.map(\.label) else {
            throw Failure("The requested input changed.")
        }
    }

    private struct Target {
        let window: AXUIElement
        let element: AXUIElement
        let info: Control
        var label: String
        let canPress: Bool
        var document: DocumentTarget?
        var videoNavigation = false
    }

    // Bind live gestures to a native canvas or a single top-level web document.
    // Revalidate both ends after pointer animation. No app or game identifiers.
    private struct DocumentTarget: Equatable {
        let page: AXUIElement
        let drop: AXUIElement
        let url: URL?

        static func == (lhs: Self, rhs: Self) -> Bool {
            lhs.url == rhs.url && CFEqual(lhs.page, rhs.page) && CFEqual(lhs.drop, rhs.drop)
        }

        static func destination(_ command: Command) -> CGPoint? {
            guard command.straightDrag, command.flags.isEmpty,
                  case .drag(let points, .left) = command.input else { return nil }
            return points.last
        }

        static func supports(_ url: URL) -> Bool {
            guard url.scheme == "https", url.user == nil, url.password == nil,
                  url.port == nil || url.port == 443, let host = url.host?.lowercased() else { return false }
            return LiveBrowser.siteURL(host) != nil
        }

        static func bind(_ start: AXUIElement, _ drop: AXUIElement, window: AXUIElement,
                         read: (AXUIElement, String) -> CFTypeRef?,
                         child: (AXUIElement, String) -> AXUIElement?) -> Self? {
            func document(_ item: AXUIElement) -> AXUIElement? {
                var node = item
                var page: AXUIElement?
                var canvas: AXUIElement?
                for _ in 0..<32 {
                    if CFEqual(node, window) { return page ?? canvas }
                    guard let role = read(node, kAXRoleAttribute) as? String else { return nil }
                    let subrole = read(node, kAXSubroleAttribute) as? String ?? ""
                    guard !subrole.contains("Dialog"), role != "AXSheet", role != "AXDialog",
                          subrole != "AXSecureTextField", read(node, "AXProtectedContent") as? Bool != true,
                          read(node, kAXEnabledAttribute) as? Bool != false else { return nil }
                    if page == nil {
                        guard ["AXGroup", "AXWebArea", "AXCanvas", "AXImage", "AXStaticText",
                               "AXScrollArea", "AXGrid", "AXRow", "AXCell", "AXTable", "AXList",
                               "AXOutline", "AXOutlineRow"].contains(role) else { return nil }
                        if role == "AXCanvas", canvas == nil { canvas = node }
                        if role == "AXWebArea" { page = node }
                    } else if role == "AXWebArea" { return nil } // embedded frame
                    guard let parent = child(node, kAXParentAttribute) else { return nil }
                    node = parent
                }
                return nil
            }
            guard let page = document(start) else { return nil }
            if !CFEqual(start, drop) {
                guard let destination = document(drop), CFEqual(page, destination) else { return nil }
            }
            if read(page, kAXRoleAttribute) as? String == "AXCanvas" {
                return Self(page: page, drop: drop, url: nil)
            }
            guard let raw = read(page, "AXURL"),
                  let url = (raw as? URL) ?? (raw as? String).flatMap(URL.init(string:)), supports(url) else { return nil }
            return Self(page: page, drop: drop, url: url)
        }
    }

    // Model-provided titles and claims about the target are never consulted.
    private struct Control: Equatable {
        let app: String
        let role: String
        let subrole: String
        let title: String
        var source: URL?
        var destination: URL?
        var insertionPoint: Int?
        var windowOrigin: CGPoint?
        var defaultBrowser = false
        var registeredBrowser = false
        var viewportBounds: CGRect?
        var finderFolder: URL?
        var navigationRow = false

        var photoshop: Bool { app == "com.adobe.Photoshop" }
        var blender: Bool { app == "org.blenderfoundation.blender" }
        var canvas: Bool {
            guard ["AXGroup", "AXScrollArea", "AXImage", "AXCanvas"].contains(role) else { return false }
            if photoshop { return ["canvas", "document canvas", "image canvas", "document view"].contains(title) }
            return blender && ["3d viewport", "3d view", "viewport"].contains(title)
        }
        var browser: Bool {
            defaultBrowser || registeredBrowser || ["com.apple.Safari", "com.google.Chrome", "com.microsoft.edgemac",
             "org.mozilla.firefox", "com.brave.Browser"].contains(app)
        }
        var gameOrigin: Bool {
            guard browser, let source, source.scheme == "https",
                  let host = source.host?.lowercased() else { return false }
            return ["play2048.co", "www.play2048.co", "2048game.com"].contains(host)
                && ["", "/"].contains(source.path)
        }
        var arrowSurface: Bool {
            // Game pages may retain focus on a non-editable button. Only
            // plain arrows can use this exception, never activation keys.
            if gameOrigin && ["AXButton", "AXStaticText"].contains(role) { return true }
            if browser { return ["AXWebArea", "AXGroup", "AXCanvas", "AXImage", "AXScrollArea"].contains(role) }
            return role == "AXCanvas" || (ordinary && ["AXList","AXOutline","AXTable","AXWindow"].contains(role))
        }
        // Browser page buttons normally require a numbered frame. Only
        // exact playback labels may use AXPress directly over live video.
        var playback: Bool {
            guard browser, source?.scheme == "https", role == "AXButton", subrole.isEmpty else { return false }
            return ["play", "pause", "play video", "pause video", "play (k)", "pause (k)",
                    "playback speed", "playback rate"].contains(title)
        }
        var details: Bool {
            guard settings || ordinary else { return false }
            if role == "AXDisclosureTriangle" { return true }
            guard role == "AXButton", subrole.isEmpty else { return false }
            let name = title.trimmingCharacters(in: CharacterSet(charactersIn: " .…"))
            return ["details","show details","more details","info","show info","more info"].contains(name)
        }
        var editor: Bool {
            ["com.apple.TextEdit", "com.apple.Stickies", "com.metaclassy.byword", "pro.writer.mac"].contains(app)
        }
        var ordinary: Bool {
            browser || editor || ["com.apple.finder","com.apple.Notes","com.apple.Preview","com.apple.iCal",
                "com.apple.reminders","com.apple.Maps","com.apple.calculator","com.apple.iWork.Pages"].contains(app)
        }
        var finder: Bool { app == "com.apple.finder" }
        var settings: Bool { app == "com.apple.systempreferences" }
        var search: Bool { role == "AXTextField" && subrole == "AXSearchField" }
    }

    // Restrict unattended links to same-site reading/navigation destinations.
    // A link can still have a script handler, so keep forms and unfamiliar routes in review.
    static func isReadingLink(_ label: String, from page: URL?, to link: URL?) -> Bool {
        guard let page, let link, page.scheme == "https", link.scheme == "https",
              let host = link.host, host == page.host, link.port == nil, page.port == nil,
              page.user == nil, page.password == nil, link.user == nil, link.password == nil,
              link.query == nil, link.fragment == nil, !link.absoluteString.contains("%"),
              host.range(of: #"^([a-z0-9-]+\.)+[a-z]{2,}$"#, options: .regularExpression) != nil,
              ![".local",".internal",".localhost",".lan",".home"].contains(where: host.hasSuffix),
              label.utf8.count <= 100, label.range(of: #"^[a-z0-9][a-z0-9 .?!,'-]*$"#, options: .regularExpression) != nil
        else { return false }
        let sections = ["docs","guides","about","help","faq","blog","articles","learn","wiki","news","reference"]
        if link.path == "/" { return ["home", "homepage"].contains(label) }
        guard let section = link.path.split(separator: "/").first, sections.contains(String(section)),
              link.path.range(of: #"^/[a-zA-Z0-9/_-]+$"#, options: .regularExpression) != nil else { return false }
        let combined = label + " " + link.path.lowercased()
        return !["delete", "remove", "submit", "sign", "login", "logout", "send", "buy", "pay", "order",
                 "checkout", "approve", "authorize", "confirm", "cancel", "unsubscribe", "install", "download",
                 "upload", "publish", "share", "reset", "password", "token", "connect", "invite", "accept",
                 "transfer", "purchase", "subscribe", "enable", "disable", "save"].contains(where: combined.contains)
    }

    // Live Hands-free can navigate a focused control in an unfamiliar app
    // without first asking the model for another frame. Editing, submission
    // and system shortcuts continue through their existing checks.
    private static func navigationKey(_ command: Command, on control: Control) -> Bool {
        guard case .key(let key) = command.input, control.subrole != "AXSecureTextField",
              ["AXList","AXOutline","AXTable","AXGrid","AXTextArea","AXTextField","AXCanvas"].contains(control.role)
        else { return false }
        if command.flags == .maskCommand { return key == codes["f"] }
        guard command.flags.isEmpty || command.flags == .maskShift else { return false }
        return ["tab","left","right","up","down","pageup","pagedown","home","end"].contains { codes[$0] == key }
    }

    private static func tabControl(_ control: Control, command: Command) -> Control? {
        guard case .key(let key) = command.input, browserTab(key, command.flags),
              control.browser, permits(command, on: control),
              !control.subrole.contains("Dialog"),
              !["AXSheet", "AXDialog", "AXMenu", "AXMenuItem", "AXSecureTextField"].contains(control.role)
        else { return nil }
        // Loading a page can change its title while the same field has focus.
        return Control(app: control.app, role: control.role, subrole: control.subrole,
                       title: "", defaultBrowser: control.defaultBrowser, registeredBrowser: control.registeredBrowser)
    }

    private static func permits(_ command: Command, on control: Control) -> Bool {
        guard control.subrole != "AXSecureTextField" else { return false }
        if case .key(let key) = command.input {
            if sessionShortcut(key, command.flags) { return true }
            if browserTab(key, command.flags) { return control.browser }
            if control.app == "com.apple.Notes", command.flags == .maskCommand, key == codes["n"] { return true }
        }
        if control.app == "com.apple.dock" {
            guard case .click(.left, 1) = command.input, command.flags.isEmpty else { return false }
            return control.role == "AXDockItem" && control.subrole == "AXApplicationDockItem"
                && control.defaultBrowser
        }
        // Never confirm the top Spotlight result with Return. It might be
        // a document, web suggestion, shortcut or command instead of an app.
        if control.app == "com.apple.Spotlight" {
            guard control.search, command.flags.isEmpty else { return false }
            switch command.input {
            case .text(let name): return LiveApp.validName(name)
            case .key(let key): return key == codes["escape"]
            default: return false
            }
        }
        if command.plainArrow && control.arrowSurface { return true }
        if case .click(.left, 1) = command.input, command.flags.isEmpty, control.details || control.playback { return true }
        if control.settings {
            switch command.input {
            case .key(let key): return command.flags == .maskCommand && key == codes["f"]
            case .text(let text): return control.search && LiveWriting.valid(text)
            case .click(.left, 1): return command.flags.isEmpty && (control.search || control.navigationRow)
            default: return false
            }
        }
        if control.photoshop || control.blender {
            // Creative apps may expose one opaque drawing surface. Only
            // navigate a positively identified canvas, never infer that a
            // blank window or text field is the viewport. No drawing or saves.
            if control.photoshop, case .key(let key) = command.input,
               control.canvas || control.role == "AXWindow" {
                if command.flags == .maskCommand { return ["0","1","=","-"].contains { codes[$0] == key } }
                if command.flags == [.maskCommand,.maskShift] { return key == codes["="] }
            }
            guard control.canvas else { return false }
            switch command.input {
            case .move, .scroll: return command.flags.isEmpty
            case .click(let button, let count):
                return button == .right && count == 1 && command.flags.isEmpty
            case .drag(_, let button):
                return control.blender && button == .center &&
                    (command.flags.isEmpty || command.flags == .maskShift || command.flags == .maskControl)
            case .key(let key):
                if control.photoshop {
                    // Hand, zoom, move and marquee tools. Applying edits stays in review.
                    return command.flags.isEmpty && ["h","z","v","m"].contains { codes[$0] == key }
                }
                let orbit = ["keypad2","keypad4","keypad6","keypad8"]
                if command.flags == .maskControl { return orbit.contains { codes[$0] == key } }
                let navigation = orbit + ["keypad1","keypad3","keypad5","keypad7","keypadplus","keypadminus","home"]
                return command.flags.isEmpty && navigation.contains { codes[$0] == key }
            default: return false
            }
        }
        guard control.ordinary else { return false }
        let role = control.role
        if case .key(let key) = command.input {
            if control.finder {
                if command.flags == [.maskCommand, .maskShift] {
                    // Home, Desktop, Documents, Applications, Utilities and Computer.
                    return ["h","d","o","a","u","c"].contains { codes[$0] == key }
                }
                if command.flags == [.maskCommand, .maskAlternate] { return key == codes["l"] } // Downloads
                if command.flags == .maskCommand {
                    return ["n","t","f","up","[","]","1","2","3","4"].contains { codes[$0] == key }
                }
            }
            if command.flags == .maskCommand {
                let keys = control.browser ? ["l","t","f","[","]"] : control.editor ? ["f","n"] : ["f"]
                return keys.contains { codes[$0] == key }
            }
            return command.flags.isEmpty && ["tab","left","right","up","down","pageup","pagedown","home","end"]
                .contains { codes[$0] == key }
        }
        guard command.flags.isEmpty else { return false }
        switch command.input {
        case .move, .scroll: return true
        case .drag(_, let button): return button == .left && ["AXWindow","AXSplitter","AXScrollBar"].contains(role)
        case .text(let text):
            return LiveWriting.valid(text) && ((control.editor && role == "AXTextArea") ||
                (role == "AXTextField" && control.subrole == "AXSearchField"))
        case .click(let button, let count):
            if control.finder {
                if button == .left && count == 2 { return control.finderFolder != nil }
                if count == 1 && control.navigationRow {
                    return true
                }
            }
            guard button == .left else { return false }
            if role == "AXTextField" || role == "AXTextArea" { return true }
            guard count == 1 else { return false }
            if role == "AXLink" {
                return control.browser && isReadingLink(control.title, from: control.source, to: control.destination)
            }
            if role == "AXRadioButton", control.subrole == "AXTabButton" { return true }
            if ["AXCell","AXRow","AXOutlineRow"].contains(role) {
                return ["com.apple.finder","com.apple.Notes","com.apple.Preview"].contains(control.app)
            }
            guard role == "AXButton", control.subrole.isEmpty else { return false }
            return ["back","forward","previous","next","show sidebar","hide sidebar","new tab","search",
                    "today","day","week","month","year","zoom in","zoom out"].contains(control.title)
        default: return false
        }
    }

    // Never use a filename, icon or model guess as evidence that double-click
    // opens a folder. Finder packages, aliases and links may execute code.
    private static func localFolder(_ url: URL) -> URL? {
        guard url.isFileURL, url.host?.isEmpty != false, url.query == nil, url.fragment == nil,
              let info = try? url.resourceValues(forKeys: [.isDirectoryKey, .isPackageKey,
                  .isSymbolicLinkKey, .isAliasFileKey, .volumeIsLocalKey]),
              info.isDirectory == true, info.isPackage == false, info.isSymbolicLink == false,
              info.isAliasFile == false, info.volumeIsLocal == true else { return nil }
        return url.standardizedFileURL
    }

    // Some AX descendants expose only AXParent. Never override an explicit
    // different window, and never walk across a sheet or protected content.
    private static func belongsToWindow(_ element: AXUIElement, _ window: AXUIElement,
                                        read: (AXUIElement, String) -> CFTypeRef?,
                                        child: (AXUIElement, String) -> AXUIElement?) -> Bool {
        if CFEqual(element, window) { return true }
        if let direct = child(element, kAXWindowAttribute) { return CFEqual(direct, window) }
        var node = element
        for _ in 0..<32 {
            guard let parent = child(node, kAXParentAttribute) else { break }
            if CFEqual(parent, window) { return true }
            guard let role = read(parent, kAXRoleAttribute) as? String,
                  !["AXWindow", "AXSheet", "AXDialog", "AXMenu", "AXApplication"].contains(role),
                  read(parent, "AXProtectedContent") as? Bool != true else { break }
            let subrole = read(parent, kAXSubroleAttribute) as? String ?? ""
            guard subrole != "AXSecureTextField", !subrole.contains("Dialog") else { break }
            node = parent
        }
        return false
    }

    private static func resolve(_ command: Command, frame: Frame, liveVideo: Bool = false,
                                blocked: ((ArrowBlock) -> Void)? = nil) -> Target? {
        let pid = frame.desktop.front
        guard !IsSecureEventInputEnabled(), let app = NSWorkspace.shared.frontmostApplication,
              app.processIdentifier == pid, app.isActive, let id = app.bundleIdentifier else { return nil }
        let root = AXUIElementCreateApplication(pid)
        AXUIElementSetMessagingTimeout(root, 0.15)
        func read(_ item: AXUIElement, _ name: String) -> CFTypeRef? {
            var value: CFTypeRef?
            return AXUIElementCopyAttributeValue(item, name as CFString, &value) == .success ? value : nil
        }
        func child(_ owner: AXUIElement, _ name: String) -> AXUIElement? {
            guard let raw = read(owner, name), CFGetTypeID(raw) == AXUIElementGetTypeID() else { return nil }
            return (raw as! AXUIElement)
        }
        // A system shortcut targets the active session, even on an empty
        // Finder desktop with no standard window or focused UI element.
        if case .key(let key) = command.input, sessionShortcut(key, command.flags) {
            let focus = child(root, kAXFocusedUIElementAttribute) ?? root
            guard read(focus, "AXProtectedContent") as? Bool != true else { return nil }
            let info = Control(app: id, role: "AXApplication",
                               subrole: read(focus, kAXSubroleAttribute) as? String ?? "", title: "")
            guard permits(command, on: info) else { return nil }
            return Target(window: root, element: focus, info: info, label: command.label, canPress: false)
        }
        // The Dock owns its items, even while a different app has focus.
        // Match the actual file URL and re-resolve it after the glide. Use
        // AXPress only, so a moving Dock cannot redirect a physical click.
        if case .click(.left, 1) = command.input, command.flags.isEmpty, let point = command.point {
            var hit: AXUIElement?
            var owner: pid_t = 0
            if AXUIElementCopyElementAtPosition(AXUIElementCreateSystemWide(), Float(point.x),
                                                Float(point.y), &hit) == .success, let hit,
               AXUIElementGetPid(hit, &owner) == .success, owner != pid {
                var actions: CFArray?
                guard NSRunningApplication(processIdentifier: owner)?.bundleIdentifier == "com.apple.dock",
                      let url = read(hit, "AXURL") as? URL, url.isFileURL,
                      let handler = NSWorkspace.shared.urlForApplication(toOpen: URL(string: "https://example.invalid")!),
                      url.standardizedFileURL == handler.standardizedFileURL,
                      let role = read(hit, kAXRoleAttribute) as? String,
                      let subrole = read(hit, kAXSubroleAttribute) as? String,
                      AXUIElementCopyActionNames(hit, &actions) == .success,
                      (actions as? [String])?.contains(kAXPressAction) == true else { return nil }
                let info = Control(app: "com.apple.dock", role: role, subrole: subrole, title: "",
                                   destination: url, defaultBrowser: true)
                guard permits(command, on: info) else { return nil }
                return Target(window: hit, element: hit, info: info, label: command.label, canPress: true)
            }
        }
        guard let window = child(root, kAXFocusedWindowAttribute),
              id == "com.apple.Spotlight" || read(window, kAXSubroleAttribute) as? String == kAXStandardWindowSubrole,
              read(window, kAXModalAttribute) as? Bool != true else { return nil }
        let element: AXUIElement
        if let point = command.point {
            var hit: AXUIElement?
            guard AXUIElementCopyElementAtPosition(AXUIElementCreateSystemWide(), Float(point.x),
                                                   Float(point.y), &hit) == .success, let hit else { return nil }
            element = hit
        } else {
            guard let focused = child(root, kAXFocusedUIElementAttribute) else { return nil }
            element = focused
        }
        AXUIElementSetMessagingTimeout(element, 0.15)
        var owner: pid_t = 0
        guard AXUIElementGetPid(element, &owner) == .success, owner == pid,
              let role = read(element, kAXRoleAttribute) as? String,
              read(element, kAXEnabledAttribute) as? Bool != false,
              belongsToWindow(element, window, read: read, child: child)
        else { return nil }
        var subrole = ""
        for name in [kAXSubroleAttribute, "AXProtectedContent"] {
            var value: CFTypeRef?
            let result = AXUIElementCopyAttributeValue(element, name as CFString, &value)
            if result == .attributeUnsupported || result == .noValue { continue }
            guard result == .success else { return nil }
            if name == kAXSubroleAttribute, let name = value as? String { subrole = name }
            else if name != "AXProtectedContent" || value as? Bool != false { return nil }
        }
        if role == "AXRadioButton", subrole.isEmpty, let group = child(element, kAXParentAttribute),
           read(group, kAXRoleAttribute) as? String == "AXTabGroup" { subrole = "AXTabButton" }
        let title = [kAXTitleAttribute, kAXDescriptionAttribute].compactMap { read(element, $0) as? String }
            .map { $0.trimmingCharacters(in: .whitespacesAndNewlines).lowercased() }
            .first(where: { !$0.isEmpty }) ?? ""
        var info = Control(app: id, role: role, subrole: subrole, title: title)
        if info.finder || info.settings, case .click(_, let count) = command.input {
            // AX often returns a row's icon or text. Only walk through passive
            // descendants, never through an embedded button, switch or checkbox.
            var item = element
            var row = false
            for _ in 0..<8 {
                guard let kind = read(item, kAXRoleAttribute) as? String else { break }
                if ["AXOutline", "AXList", "AXTable"].contains(kind) {
                    info.navigationRow = row && (info.finder || kind == "AXOutline"
                        || read(item, kAXSubroleAttribute) as? String == "AXSidebar")
                    break
                }
                guard ["AXStaticText","AXImage","AXGroup","AXCell","AXRow","AXOutlineRow"].contains(kind)
                else { break }
                if ["AXRow","AXOutlineRow"].contains(kind) { row = true }
                if info.finder, count == 2, let url = read(item, "AXURL") as? URL {
                    info.finderFolder = localFolder(url)
                    // Never let an ancestor's folder URL authorize a different item.
                    break
                }
                guard let parent = child(item, kAXParentAttribute) else { break }
                item = parent
            }
        }
        // Apply the same native toolbar and web-content boundaries to the
        // registered default browser, including browsers outside the known list.
        if !info.browser, let bundle = app.bundleURL {
            let url = URL(string: "https://example.invalid")!
            let workspace = NSWorkspace.shared
            info.defaultBrowser = bundle.standardizedFileURL == workspace.urlForApplication(toOpen: url)?.standardizedFileURL
            if !info.browser, case .key(let key) = command.input, browserTab(key, command.flags),
               workspace.urlsForApplications(toOpen: url).contains(where: { $0.standardizedFileURL == bundle.standardizedFileURL }),
               workspace.urlsForApplications(toOpen: URL(string: "http://example.invalid")!).contains(where: {
                   $0.standardizedFileURL == bundle.standardizedFileURL
               }) {
                info.registeredBrowser = true
            }
        }
        // A tab chord is delivered to the active browser, never to an AX
        // button. Chromium can omit the AXParent chain of a sidebar or a
        // focused web child. Its PID and AXWindow were checked above. Keep
        // the actual focus identity for revalidation just before key-down.
        if case .key(let key) = command.input, browserTab(key, command.flags) {
            guard let bound = tabControl(info, command: command) else { return nil }
            return Target(window: window, element: element, info: bound, label: command.label, canPress: false)
        }
        if liveVideo, !info.browser, !info.settings, id != "com.apple.Spotlight",
           navigationKey(command, on: info) {
            return Target(window: window, element: element, info: info, label: command.label,
                          canPress: false, videoNavigation: true)
        }
        if liveVideo, command.flags.isEmpty {
            // A click, scroll or drag on passive content needs no second model
            // turn. Links, buttons, forms and dialogs retain their own checks.
            let endpoint: AXUIElement?
            switch command.input {
            case .drag:
                var drop: AXUIElement?
                if let end = DocumentTarget.destination(command),
                   AXUIElementCopyElementAtPosition(AXUIElementCreateSystemWide(), Float(end.x),
                                                     Float(end.y), &drop) == .success, let drop,
                   AXUIElementGetPid(drop, &owner) == .success, owner == pid {
                    endpoint = drop
                } else { endpoint = nil }
            case .click(_, 1), .scroll: endpoint = element
            default: endpoint = nil
            }
            if let endpoint, let doc = DocumentTarget.bind(element, endpoint, window: window, read: read, child: child),
               doc.url != nil || !info.browser {
                return Target(window: window, element: element, info: info, label: command.label,
                              canPress: false, document: doc)
            }
        }
        if info.browser {
            // A web page can imitate a native toolbar button or search field.
            var node = element
            var inDialog = false
            for _ in 0..<32 {
                if CFEqual(node, window) { break }
                guard let current = read(node, kAXRoleAttribute) as? String else { return nil }
                if (command.plainArrow || liveVideo) && (current == "AXGroup" || current == "AXSheet" || current == "AXDialog") {
                    let sub = read(node, kAXSubroleAttribute) as? String ?? ""
                    inDialog = inDialog || current != "AXGroup" || sub.contains("Dialog")
                }
                if current == "AXWebArea" {
                    switch command.input {
                    case .move, .scroll: break
                    case .key where command.plainArrow:
                        if info.source == nil {
                            let url = read(node, "AXURL")
                            info.source = (url as? URL) ?? (url as? String).flatMap(URL.init(string:))
                        }
                        if inDialog || !info.arrowSurface {
                            if info.gameOrigin { blocked?(inDialog ? .dialog : .control) }
                            return nil
                        }
                    case .key where command.flags == .maskCommand: break
                    case .click(.left, 1) where liveVideo && !inDialog && role == "AXButton" && info.source == nil:
                        let url = read(node, "AXURL")
                        info.source = (url as? URL) ?? (url as? String).flatMap(URL.init(string:))
                        guard info.playback else { return nil }
                    case .click where role == "AXLink" && info.source == nil:
                        guard let source = read(node, "AXURL") as? URL else { return nil }
                        info.source = source
                        info.destination = read(element, "AXURL") as? URL
                    default: return nil
                    }
                }
                guard let parent = child(node, kAXParentAttribute) else { return nil }
                node = parent
            }
            guard CFEqual(node, window), !info.playback || !inDialog else { return nil }
        }
        guard permits(command, on: info) else { return nil }
        if case .drag(let points, .center) = command.input {
            guard let position = read(element, kAXPositionAttribute), let size = read(element, kAXSizeAttribute),
                  CFGetTypeID(position) == AXValueGetTypeID(), CFGetTypeID(size) == AXValueGetTypeID() else { return nil }
            var origin = CGPoint.zero
            var extent = CGSize.zero
            guard AXValueGetValue(position as! AXValue, .cgPoint, &origin),
                  AXValueGetValue(size as! AXValue, .cgSize, &extent), extent.width > 8, extent.height > 8 else { return nil }
            let bounds = CGRect(origin: origin, size: extent).insetBy(dx: 4, dy: 4)
            guard points.allSatisfy({ bounds.contains($0) }) else { return nil }
            info.viewportBounds = bounds
        }
        if case .text = command.input {
            guard read(element, kAXFocusedAttribute) as? Bool == true,
                  let value = read(element, kAXSelectedTextRangeAttribute),
                  CFGetTypeID(value) == AXValueGetTypeID() else { return nil }
            var range = CFRange(location: 0, length: 0)
            var writable: DarwinBoolean = false
            guard AXValueGetValue(value as! AXValue, .cfRange, &range), range.location >= 0, range.length == 0,
                  AXUIElementIsAttributeSettable(element, kAXSelectedTextAttribute as CFString, &writable) == .success,
                  writable.boolValue else { return nil }
            info.insertionPoint = range.location
        }
        if case .drag(_, .left) = command.input, role == "AXWindow" {
            guard let point = command.point, let value = read(window, kAXPositionAttribute),
                  CFGetTypeID(value) == AXValueGetTypeID() else { return nil }
            var origin = CGPoint.zero
            var writable: DarwinBoolean = false
            guard AXValueGetValue(value as! AXValue, .cgPoint, &origin),
                  (0...26).contains(point.y - origin.y),
                  AXUIElementIsAttributeSettable(window, kAXPositionAttribute as CFString, &writable) == .success,
                  writable.boolValue else { return nil }
            info.windowOrigin = origin
        }
        var actions: CFArray?
        let press = ["AXButton", "AXLink", "AXRadioButton", "AXDisclosureTriangle"].contains(role)
        if press {
            guard AXUIElementCopyActionNames(element, &actions) == .success,
                  (actions as? [String])?.contains(kAXPressAction) == true else { return nil }
        }
        return Target(window: window, element: element, info: info, label: command.label, canPress: press)
    }

    // Exercise the same parser and event builder as production. The only sink
    // here is a local array. No permissions, input posting or real apps.
    private static func checkPressEvents(_ frame: Frame) throws {
        let pid = frame.desktop.front
        let app = Route.application(pid)
        func key(_ names: [String]) -> [String: Any] { ["type":"keypress", "keys":names] }
        func events(_ action: [String: Any], reviewed: Bool = true, held: CGEventFlags = [],
                    secure: Bool = false) throws -> [(CGEvent, Route)] {
            let command = try parse([action], frame: frame)[0]
            var result: [(CGEvent, Route)] = []
            try emitPress(command, pid: pid, sessionAuthorized: reviewed, held: held, secure: secure) {
                result.append(($0, $1))
            }
            return result
        }
        for chord in [["command", "option", "esc"], ["Alt+Cmd+Escape"], ["shift", "⌘", "⌥", "escape"]] {
            precondition((try? events(key(chord))) == nil)
        }
        let hover: [String: Any] = ["type":"hover", "x":0, "y":0]
        precondition((try? events(hover, held: .maskControl)) == nil)
        precondition((try? events(hover, secure: true)) == nil)
        precondition((try? parse([hover, key(["enter"])], frame: frame)) == nil)
        precondition((try? events(["type":"hover", "x":0, "y":0, "button":"left"])) == nil)
        let cases: [([String], Int64, CGEventFlags, Route)] = [
            (["cmd","K"], 40, .maskCommand, app),
            (["⌘K"], 40, .maskCommand, app),
            (["Command + Shift + K"], 40, [.maskCommand,.maskShift], app),
            (["cmd","space"], 49, .maskCommand, .session),
            (["⌘Spacebar"], 49, .maskCommand, .session),
            (["ctrl","space"], 49, .maskControl, app),
            (["ctrl","tab"], 48, .maskControl, app),
            (["ctrl","shift","tab"], 48, [.maskControl,.maskShift], app),
            (["cmd","shift","["], 33, [.maskCommand,.maskShift], app),
            (["cmd","shift","]"], 30, [.maskCommand,.maskShift], app),
            (["option","command","arrow down"], 125, [.maskAlternate,.maskCommand], app),
            (["Command-Option-Up"], 126, [.maskAlternate,.maskCommand], app),
            (["⌥⌘↓"], 125, [.maskAlternate,.maskCommand], app),
            (["cmd opt arrow up"], 126, [.maskAlternate,.maskCommand], app),
            (["option","arrowleft"], 123, .maskAlternate, app),
            (["meta","+"], 24, [.maskCommand,.maskShift], app),
            (["⌘⇧/"], 44, [.maskCommand,.maskShift], app),
            (["fn","F12"], 111, .maskSecondaryFn, app),
            (["F1"], 122, [], app), (["F20"], 90, [], app),
            (["return"], 36, [], app), (["keypadenter"], 76, [], app)
        ]
        for (names, code, flags, route) in cases {
            let pair = try events(key(names))
            guard pair.count == 2, pair[0].0.type == .keyDown, pair[1].0.type == .keyUp,
                  pair.allSatisfy({ event, path in
                      path == route && event.flags == flags && event.getIntegerValueField(.keyboardEventKeycode) == code
                  }) else { throw Failure("Incorrect key event pair for " + names.joined(separator: " + ")) }
        }
        let spotlight = key(["cmd", "space"])
        for chord in [["cmd","tab"], ["cmd","shift","tab"]] {
            let shortcut = key(chord)
            let switcher = try events(shortcut)
            let modifiers: CGEventFlags = chord.count == 2 ? .maskCommand : [.maskCommand,.maskShift]
            guard switcher.allSatisfy({ $0.1 == .session }),
                  switcher.map({ $0.0.type }) == [.flagsChanged,.keyDown,.keyUp,.flagsChanged],
                  switcher.map({ $0.0.flags }) == [.maskCommand,modifiers,modifiers,[]],
                  switcher.map({ $0.0.getIntegerValueField(.keyboardEventKeycode) }) == [55,48,48,55],
                  (try? events(shortcut, reviewed: false)) == nil,
                  (try? events(shortcut, held: .maskShift)) == nil,
                  (try? events(shortcut, secure: true)) == nil,
                  (try? parse([shortcut, spotlight], frame: frame)) == nil
            else { throw Failure("Application switcher modifier or review validation failed.") }
        }
        let context: [String: Any] = ["type":"click","button":"right","keys":["option"],"x":20,"y":30]
        let right = try events(context)
        let double = try events(["type":"double_click","x":20,"y":30])
        guard right.count == 2, right[0].0.type == .rightMouseDown, right[1].0.type == .rightMouseUp,
              right.allSatisfy({ event, path in
                  path == .mouse && event.location == CGPoint(x: 40, y: 60) && event.flags == .maskAlternate &&
                  event.getIntegerValueField(.mouseEventButtonNumber) == 1 &&
                  event.getIntegerValueField(.mouseEventClickState) == 1
              }),
              double.map({ $0.0.type }) == [.leftMouseDown,.leftMouseUp,.leftMouseDown,.leftMouseUp],
              double.map({ $0.0.getIntegerValueField(.mouseEventClickState) }) == [1,1,2,2],
              (try? events(spotlight, reviewed: false)) == nil,
              (try? events(spotlight, held: .maskControl)) == nil,
              (try? events(spotlight, secure: true)) == nil,
              (try? parse([spotlight, context], frame: frame)) == nil,
              (try? events(key(["F21"]))) == nil, (try? events(key(["cmd+command+k"]))) == nil
        else { throw Failure("Mouse event or system shortcut validation failed.") }
    }

    static func selfTest() throws {
        let mock = Desktop(display: 1, bounds: CGRect(x: 0, y: 0, width: 2880, height: 1800),
                           pixelsWide: 5760, pixelsHigh: 3600, front: 123)
        for distance in [CGFloat(0), 1400, 6000] {
            guard PointerSpeed.fast.approachTime(distance: distance, directDrag: false) <= 0.075,
                  PointerSpeed.normal.approachTime(distance: distance, directDrag: false) <= 0.165,
                  PointerSpeed.slow.approachTime(distance: distance, directDrag: false) > 0.2
            else { throw Failure("Pointer motion budget exceeded.") }
        }
        for x in [mock.bounds.minX, mock.bounds.maxX] {
            for y in [mock.bounds.minY, mock.bounds.maxY] {
                let transform = Pointer.orientation(at: CGPoint(x: x, y: y), in: mock.bounds)
                let corner = CGPoint(x: x, y: y)
                let origin = Pointer.labelOrigin(at: corner, in: mock.bounds, width: 120)
                guard mock.bounds.contains(CGRect(origin: origin, size: CGSize(width: 120, height: 24))),
                      Pointer.glide(from: .zero, to: corner, fraction: 0) == .zero,
                      Pointer.glide(from: .zero, to: corner, fraction: 1) == corner else {
                    throw Failure("Invalid cursor endpoint or action label.")
                }
                let center = CGPoint(x: 7, y: -10).applying(transform)
                guard CGPoint.zero.applying(transform) == .zero,
                      mock.bounds.insetBy(dx: 6, dy: 9).contains(CGPoint(x: x + center.x, y: y + center.y))
                else { throw Failure("Pointer outside the display.") }
            }
        }
        let frame = Frame(desktop: mock, width: 1440, height: 900, taken: .now)
        try checkPressEvents(frame)
        let click: [String: Any] = ["type": "click", "x": 20, "y": 30, "button": "left"]
        let valid = try parse([click, ["type":"keypress", "keys":["CMD","a"]],
                              ["type":"type", "text":"Hello"], ["type":"screenshot"]], frame: frame)
        func eligible(_ action: [String: Any], _ role: String, _ subrole: String = "",
                      app: String = "com.apple.TextEdit", title: String = "", handler: Bool = false) -> Bool {
            guard let input = try? parse([action], frame: frame).first else { return false }
            return permits(input, on: Control(app: app, role: role, subrole: subrole, title: title, defaultBrowser: handler))
        }
        var game = Control(app: "org.example.custom", role: "AXButton", subrole: "", title: "",
                           source: URL(string: "https://play2048.co/"), defaultBrowser: true)
        guard game.arrowSurface else { throw Failure("Game button not recognized.") }
        for role in ["AXTextField", "AXTextArea", "AXComboBox", "AXSlider"] {
            let field = Control(app: game.app, role: role, subrole: "", title: "", source: game.source, defaultBrowser: true)
            guard !field.arrowSurface else { throw Failure("Unsafe game control.") }
        }
        for link in ["https://play2048.co.example.org/", "https://play2048.co/account", "https://example.org/"] {
            game.source = URL(string: link)
            guard !game.arrowSurface else { throw Failure("Unverified game button.") }
        }
        let dock = "com.apple.dock"
        guard eligible(click, "AXDockItem", "AXApplicationDockItem", app: dock, handler: true),
              !eligible(click, "AXDockItem", "AXApplicationDockItem", app: dock),
              !eligible(click, "AXDockItem", "AXDocumentDockItem", app: dock, handler: true),
              !eligible(["type":"click","button":"right","x":20,"y":30], "AXDockItem", "AXApplicationDockItem", app: dock, handler: true),
              eligible(click, "AXRadioButton", "AXTabButton", app: "org.example.custom", handler: true),
              !eligible(click, "AXButton", app: "org.example.custom", title: "submit", handler: true)
        else { throw Failure("Default browser and Dock policy failed.") }
        for keys in [["ctrl","tab"],["ctrl","shift","tab"],["cmd","shift","["],["cmd","shift","]"]] {
            let tab: [String: Any] = ["type":"keypress","keys":keys]
            guard eligible(tab, "AXWebArea", app: "com.apple.Safari"),
                  eligible(tab, "AXWindow", app: "org.example.custom", handler: true),
                  !eligible(tab, "AXWindow", app: "org.example.custom"),
                  !eligible(tab, "AXTextField", "AXSecureTextField", app: "com.apple.Safari"),
                  eligible(["type":"keypress","keys":["cmd","tab"]], "AXWindow", app: "com.apple.Safari"),
                  !eligible(["type":"keypress","keys":["cmd","s"]], "AXWindow", app: "org.example.custom", handler: true)
            else { throw Failure("Browser tab action policy failed.") }
        }
        let type: [String: Any] = ["type":"type", "text":"Draft"]
        func key(_ names: String...) -> [String: Any] { ["type":"keypress", "keys":names] }
        let finder = "com.apple.finder"
        let settings = "com.apple.systempreferences"
        let spotlight = "com.apple.Spotlight"
        guard eligible(click, "AXButton", app: settings, title: "details…"),
              eligible(click, "AXButton", app: settings, title: "details..."),
              eligible(click, "AXDisclosureTriangle", app: settings),
              !eligible(click, "AXButton", app: settings, title: "delete details"),
              !eligible(click, "AXButton", "AXCloseButton", app: settings, title: "details"),
              !eligible(click, "AXSwitch", app: settings, title: "details"),
              eligible(key("cmd","opt","ArrowDown"), "AXWebArea", app: "org.example.custom", handler: true),
              !eligible(key("cmd","opt","ArrowDown"), "AXWebArea", app: "org.example.custom"),
              !eligible(key("cmd","opt","ArrowUp"), "AXTextField", "AXSecureTextField", app: "com.apple.Safari"),
              eligible(key("Down Arrow"), "AXWebArea", app: "org.example.custom", handler: true),
              eligible(key("ArrowUp"), "AXCanvas", app: "org.example.custom"),
              !eligible(key("ArrowLeft"), "AXSecureTextField", "AXSecureTextField", app: "com.apple.Safari"),
              !eligible(key("cmd","up"), "AXWebArea", app: "com.apple.Safari")
        else { throw Failure("Details or arrow navigation policy failed.") }
        for chord in [key("cmd","tab"), key("cmd","shift","tab"), key("cmd","space")] {
            guard eligible(chord, "AXWindow", app: "org.example.custom"),
                  !eligible(chord, "AXTextField", "AXSecureTextField")
            else { throw Failure("System shortcut policy failed.") }
        }
        for chord in [key("cmd","shift","h"), key("cmd","shift","o"), key("cmd","shift","d"),
                      key("cmd","option","l"), key("cmd","up"), key("cmd","2")] {
            guard eligible(chord, "AXOutline", app: finder),
                  !eligible(chord, "AXWindow", app: settings)
            else { throw Failure("Finder shortcut policy failed.") }
        }
        let double = try parse([["type":"double_click","x":20,"y":30]], frame: frame)[0]
        var folder = Control(app: finder, role: "AXRow", subrole: "", title: "Work")
        var sidebar = Control(app: settings, role: "AXStaticText", subrole: "", title: "Displays")
        guard !permits(double, on: folder), !permits(valid[0], on: sidebar),
              localFolder(URL(fileURLWithPath: "/System/Library/CoreServices/Finder.app")) == nil,
              localFolder(URL(fileURLWithPath: "/System/Library/CoreServices/Finder.app/Contents/Info.plist")) == nil
        else { throw Failure("Unverified folder or sidebar target.") }
        folder.finderFolder = localFolder(URL(fileURLWithPath: "/System/Library"))
        sidebar.navigationRow = true
        guard permits(double, on: folder), permits(valid[0], on: sidebar),
              !permits(double, on: sidebar), !eligible(click, "AXCheckBox", app: settings),
              !eligible(click, "AXButton", app: settings, title: "allow"),
              eligible(key("cmd","f"), "AXWindow", app: settings),
              eligible(type, "AXTextField", "AXSearchField", app: settings),
              eligible(type, "AXTextField", "AXSearchField", app: spotlight),
              !eligible(key("enter"), "AXTextField", "AXSearchField", app: spotlight),
              !eligible(key("cmd","delete"), "AXRow", app: finder),
              !eligible(key("cmd","o"), "AXRow", app: finder),
              eligible(key("cmd","l"), "AXWebArea", app: "org.example.custom", handler: true),
              !eligible(key("cmd","l"), "AXWebArea", app: "org.example.custom")
        else { throw Failure("Hands-free navigation policy failed.") }
        guard eligible(click, "AXTextArea"), eligible(click, "AXRadioButton", "AXTabButton", app: "com.apple.Safari"),
              eligible(type, "AXTextArea"), eligible(type, "AXTextField", "AXSearchField"),
              !eligible(type, "AXTextField", "AXSecureTextField"),
              !eligible(type, "AXTextArea", app: "com.apple.Terminal"),
              !eligible(type, "AXTextArea", app: "com.apple.Notes"),
              !eligible(click, "AXButton", title: "send"), !eligible(click, "AXButton", title: "buy"),
              !eligible(click, "AXButton", title: "allow"), !eligible(click, "AXUnknown"),
              eligible(["type":"keypress", "keys":["tab"]], "AXTextArea"),
              !eligible(["type":"keypress", "keys":["return"]], "AXTextArea"),
              !eligible(["type":"keypress", "keys":["cmd","v"]], "AXTextArea"),
              !eligible(["type":"keypress", "keys":["cmd","delete"]], "AXTextArea"),
              !LiveDesktop().permitsHandsFree([click]) else { throw Failure("Hands-free action policy failed.") }
        let now = ContinuousClock.now
        var activity = Activity()
        activity.record(source: getpid(), now: now)
        guard activity.revision == 0 else { throw Failure("Live interrupted its own input.") }
        activity.record(source: 0, now: now)
        activity.record(source: 0, now: now.advanced(by: .seconds(1)))
        guard activity.revision == 2,
              activity.waiting(at: now.advanced(by: .seconds(2)), buttons: 0),
              activity.waiting(at: now.advanced(by: .seconds(3)), buttons: 1),
              !activity.waiting(at: now.advanced(by: .seconds(3)), buttons: 0)
        else { throw Failure("Manual takeover timing failed.") }
        var motion = Activity()
        motion.record(source: 0, motionOnly: true, now: now)
        guard motion.waiting(at: now + .milliseconds(430), buttons: 0),
              !motion.waiting(at: now + .milliseconds(460), buttons: 0) else { throw Failure("Motion hold failed.") }
        motion.record(source: 0, now: now)
        motion.record(source: 0, motionOnly: true, now: now + .milliseconds(100))
        guard motion.waiting(at: now + .seconds(1), buttons: 0) else { throw Failure("Motion shortened click hold.") }
        var stale = frame
        stale.revision = 42
        do {
            try LiveDesktop().check(stale)
            throw Failure("Stale target survived manual input.")
        } catch is Takeover {}
        let expired = Frame(desktop: mock, width: 1440, height: 900, taken: .now.advanced(by: .seconds(-21)))
        guard (try? LiveDesktop().check(expired)) == nil,
              frame.taken.duration(to: frame.expires) == .seconds(20),
              frame.relative(frame.location(720, 450)) == CGPoint(x: 0.5, y: 0.5),
              numbered(valid).hasPrefix("1. Left click at (20, 30)\n2. Press Command + a\n"),
              valid.first?.point == CGPoint(x: 40, y: 60),
              mock.appKitPoint(frame.location(20, 30)) == CGPoint(x: 40, y: 1740),
              mock.appKitPoint(frame.location(1439, 899)) == CGPoint(x: 2878, y: 2),
              valid.map(\.label) == ["Left click at (20, 30)", "Press Command + a", "Type \"Hello\"", "Capture primary screen"],
              (try? parse([click], frame: nil)) == nil,
              (try? parse(Array(repeating: click, count: 9), frame: frame)) == nil else {
            throw Failure("Desktop command validation failed.")
        }
        let drag: [String: Any] = ["type":"drag", "keys":["shift"],
                                   "path":[["x":10, "y":20], ["x":30, "y":20], ["x":30, "y":22]]]
        let parsed = try parse([drag], frame: frame)
        var plainDrag = drag
        plainDrag["keys"] = [String]()
        guard eligible(plainDrag, "AXSplitter"), !eligible(plainDrag, "AXCell"),
              !eligible(drag, "AXWindow") else { throw Failure("Hands-free drag policy failed.") }
        let blender = "org.blenderfoundation.blender"
        let photoshop = "com.adobe.Photoshop"
        let right: [String: Any] = ["type":"click","button":"right","keys":[String](),"x":20,"y":30]
        var pan = drag
        pan["type"] = "middle_drag"
        let plan = try parse([pan], frame: frame)[0]
        guard case .drag(_, .center) = plan.input, plan.label.hasPrefix("Shift + Middle drag "),
              eligible(pan, "AXGroup", app: blender, title: "3d viewport"),
              eligible(right, "AXGroup", app: blender, title: "3d viewport"),
              eligible(right, "AXImage", app: photoshop, title: "canvas"),
              !eligible(right, "AXButton", app: photoshop, title: "save"),
              !eligible(pan, "AXWindow", app: blender), !eligible(pan, "AXSplitter"),
              !eligible(plainDrag, "AXGroup", app: blender, title: "3d viewport"),
              !eligible(plainDrag, "AXImage", app: photoshop, title: "canvas"),
              eligible(["type":"keypress","keys":["h"]], "AXGroup", app: photoshop, title: "canvas"),
              eligible(["type":"keypress","keys":["cmd","+"]], "AXWindow", app: photoshop),
              eligible(["type":"keypress","keys":["ctrl","keypad4"]], "AXGroup", app: blender, title: "3d viewport"),
              !eligible(["type":"keypress","keys":["h"]], "AXTextField", app: photoshop, title: "canvas"),
              !eligible(["type":"keypress","keys":["cmd","s"]], "AXImage", app: photoshop, title: "canvas"),
              !eligible(["type":"keypress","keys":["x"]], "AXGroup", app: blender, title: "3d viewport")
        else { throw Failure("Creative tool or viewport action policy failed.") }
        let phases: [DragPhase] = [.down, .move, .up]
        let middle = try phases.map { try dragEvent($0, button: .center, point: .zero, flags: plan.flags) }
        guard middle.map(\.type) == [.otherMouseDown, .otherMouseDragged, .otherMouseUp],
              middle.allSatisfy({ $0.flags == .maskShift && $0.getIntegerValueField(.mouseEventButtonNumber) == 2 })
        else { throw Failure("Middle button pan events failed.") }
        guard case .drag(let points, .left) = parsed[0].input,
              points.count == 7, points[0] == CGPoint(x:20, y:40),
              points[5] == CGPoint(x:60, y:40), points[6] == CGPoint(x:60, y:44),
              parsed[0].point == points[0], parsed[0].flags == .maskShift,
              numbered(parsed) == "1. Shift + Left drag (10, 20) → (30, 20) → (30, 22)",
              (try? parse([drag], frame: nil)) == nil else { throw Failure("Invalid drag mapping.") }
        // Exercise both preview paths with a synthetic image and no input or capture.
        let driver = LiveDesktop()
        guard let bitmap = CGContext(data: nil, width: frame.width, height: frame.height,
                                     bitsPerComponent: 8, bytesPerRow: 0, space: CGColorSpaceCreateDeviceRGB(),
                                     bitmapInfo: CGImageAlphaInfo.noneSkipLast.rawValue),
              let image = bitmap.makeImage() else { throw Failure("Missing drag preview fixture.") }
        driver.frame = frame
        driver.jpeg = compress(image, limit: 512 * 1024)
        guard let marked = try driver.preview([drag]), marked.labels == numbered(parsed),
              marked.points == [frame.relative(points[0])], marked.markedJPEG() != nil else {
            throw Failure("Invalid drag preview.")
        }
        let start = ["x":0, "y":0]
        let invalid: [[String: Any]] = [
            ["type":"drag", "path":[start]], ["type":"drag", "path":[start, start]],
            ["type":"drag", "path":[start, ["x":1440, "y":1]]],
            ["type":"drag", "path":[start, ["x":1, "y":900]]],
            ["type":"drag", "path":[start, ["x":1439, "y":899], start]],
            ["type":"drag", "path":[start, ["x":1, "y":1, "z":2]]],
            ["type":"drag", "path":[start, ["x":1, "y":1]], "button":"right"],
            ["type":"move", "x":1440, "y":0], ["type":"move", "x":false, "y":2],
            ["type":"move", "x":2.5, "y":0], ["type":"move", "x":0, "y":-1],
            ["type":"keypress", "keys":["command","a","b"]], ["type":"shell"],
            ["type":"type", "text":"hidden\ncommand"], ["type":"type", "text":String(repeating:"x", count:513)],
            ["type":"screenshot", "x":1]
        ]
        for action in invalid where (try? parse([click, action], frame: frame)) != nil {
            throw Failure("An invalid desktop command was accepted.")
        }
    }
}
