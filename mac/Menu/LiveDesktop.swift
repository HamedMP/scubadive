import AppKit
import ScreenCaptureKit

/// One screenshot authorizes coordinate mapping for at most one approved batch.
/// The caller presents preview(_:) and retains the same actions for execute(_:).
@MainActor final class LiveDesktop {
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
    }

    private struct Frame {
        let desktop: Desktop
        let width: Int
        let height: Int
        let taken: ContinuousClock.Instant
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
    }

    private var jpeg: Data?
    private var frame: Frame?
    var expires: ContinuousClock.Instant? { frame?.expires }

    func discard() {
        frame = nil
        jpeg = nil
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
    private static func compress(_ image: CGImage, limit: Int) -> Data? {
        let rep = NSBitmapImageRep(cgImage: image)
        for quality in [0.72, 0.48, 0.30, 0.16] {
            if let jpeg = rep.representation(using: .jpeg, properties: [.compressionFactor: quality]),
               jpeg.count <= limit { return jpeg }
        }
        return nil
    }

    func screenshot(jpegLimit: Int) async throws -> Data {
        guard !busy else { throw Failure("The desktop is busy.") }
        busy = true
        defer { busy = false }
        discard()
        try Task.checkCancellation()
        guard CGPreflightScreenCaptureAccess() else {
            throw Failure("Allow Screen Recording for Scubadive in System Settings.")
        }
        let before = try Self.desktop()
        let content = try await SCShareableContent.excludingDesktopWindows(false, onScreenWindowsOnly: true)
        guard let display = content.displays.first(where: { $0.displayID == before.display }),
              display.width > 0, display.height > 0 else { throw Failure("Primary display unavailable.") }
        let own = content.applications.filter { $0.processID == getpid() }
        // A menu-only app may have no entry in applications. In that case
        // exclude its visible windows directly by their WindowServer IDs.
        let filter: SCContentFilter
        if own.isEmpty {
            let ids = Set(NSApp.windows.map(\.windowNumber))
            let windows = content.windows.filter {
                $0.owningApplication?.processID == getpid() || ids.contains(Int($0.windowID))
            }
            filter = SCContentFilter(display: display, excludingWindows: windows)
        } else {
            filter = SCContentFilter(display: display, excludingApplications: own, exceptingWindows: [])
        }
        let config = SCStreamConfiguration()
        config.width = min(1440, display.width)
        config.height = max(1, config.width * display.height / display.width)
        config.showsCursor = true
        try Task.checkCancellation()
        let taken = ContinuousClock.now
        let image = try await SCScreenshotManager.captureImage(contentFilter: filter, configuration: config)
        try Task.checkCancellation()
        var scaled = image
        while true {
            try Task.checkCancellation()
            if let jpeg = Self.compress(scaled, limit: jpegLimit) {
                guard try Self.desktop() == before else {
                    throw Failure("The active app or display changed. Request a new screenshot.")
                }
                let snapshot = Frame(desktop: before, width: scaled.width, height: scaled.height, taken: taken)
                guard snapshot.expires > .now else { throw Failure("Screen capture timed out.") }
                frame = snapshot
                self.jpeg = jpeg
                return jpeg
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

    private enum Input {
        case capture
        case click(CGMouseButton, Int)
        case move
        case scroll(Int32, Int32)
        case key(CGKeyCode)
        case text(String)
    }

    private struct Command {
        let input: Input
        let label: String
        let point: CGPoint?
        let flags: CGEventFlags
    }

    // Physical macOS virtual key codes, using US keyboard labels for shortcuts.
    private static let codes: [String: CGKeyCode] = [
        "a":0, "s":1, "d":2, "f":3, "h":4, "g":5, "z":6, "x":7, "c":8, "v":9,
        "b":11, "q":12, "w":13, "e":14, "r":15, "y":16, "t":17, "1":18, "2":19,
        "3":20, "4":21, "6":22, "5":23, "=":24, "9":25, "7":26, "-":27, "8":28,
        "0":29, "]":30, "o":31, "u":32, "[":33, "i":34, "p":35, "enter":36,
        "l":37, "j":38, "'":39, "k":40, ";":41, "\\":42, ",":43, "/":44, "n":45,
        "m":46, ".":47, "tab":48, "space":49, "`":50, "backspace":51, "escape":53,
        "home":115, "pageup":116, "delete":117, "end":119, "pagedown":121,
        "left":123, "right":124, "down":125, "up":126
    ]

    private static func parse(_ actions: [[String: Any]], frame: Frame?) throws -> [Command] {
        let invalid = Failure("Unsupported or invalid desktop action. Request a smaller, supported batch.")
        guard (1...8).contains(actions.count) else { throw invalid }
        var textBytes = 0
        return try actions.map { action in
            guard let kind = action["type"] as? String, kind.utf8.count <= 16 else { throw invalid }
            func fields(_ names: String...) throws {
                guard action.keys.allSatisfy({ $0 == "type" || names.contains($0) }) else { throw invalid }
            }
            if kind == "screenshot" {
                try fields()
                return Command(input: .capture, label: "Capture primary screen", point: nil, flags: [])
            }
            guard let frame else { throw Failure("Request a screenshot before sending input.") }
            func number(_ key: String, _ range: ClosedRange<Int>) throws -> Int {
                guard let value = action[key] as? NSNumber, CFGetTypeID(value) != CFBooleanGetTypeID(),
                      let n = Int(exactly: value.doubleValue), range.contains(n) else { throw invalid }
                return n
            }
            var flags = CGEventFlags()
            var labels = [String]()
            var key: (String, CGKeyCode)?
            if let raw = action["keys"], !(raw is NSNull) {
                guard let keys = raw as? [String], keys.count <= 5 else { throw invalid }
                for name in keys {
                    guard name.utf8.count <= 16 else { throw invalid }
                    let lower = name.lowercased()
                    let flag: CGEventFlags
                    let label: String
                    switch lower {
                    case "cmd", "command", "meta", "super": flag = .maskCommand; label = "Command"
                    case "ctrl", "control": flag = .maskControl; label = "Control"
                    case "alt", "option": flag = .maskAlternate; label = "Option"
                    case "shift": flag = .maskShift; label = "Shift"
                    default:
                        let aliases = ["arrowleft":"left", "arrowright":"right", "arrowdown":"down",
                                       "arrowup":"up", "return":"enter", "esc":"escape", " ":"space"]
                        let normalized = aliases[lower] ?? lower
                        guard kind == "keypress", key == nil, let code = codes[normalized] else { throw invalid }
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
                return Command(input: .key(key.1), label: "Press " + prefix + key.0,
                               point: nil, flags: flags)
            }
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
            case "move":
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

    func preview(_ actions: [[String: Any]]) throws -> Preview? {
        let commands = try Self.parse(actions, frame: frame)
        guard actions.contains(where: { $0["type"] as? String != "screenshot" }) else { return nil }
        guard let frame, frame.expires > .now, let jpeg, let image = NSImage(data: jpeg) else {
            discard()
            throw Failure("The screenshot expired. Request a new screenshot.")
        }
        self.jpeg = nil
        return Preview(image: image, points: commands.map { $0.point.map(frame.relative) },
                       labels: Self.numbered(commands), expires: frame.expires)
    }

    private static func check(_ frame: Frame) throws {
        try Task.checkCancellation()
        guard frame.expires > .now,
              try desktop() == frame.desktop, frame.desktop.front != getpid(),
              NSApp.keyWindow == nil else {
            throw Failure("The screenshot expired or focus changed. Request a new screenshot.")
        }
        guard AXIsProcessTrusted(), CGPreflightScreenCaptureAccess() else {
            throw Failure("Allow Accessibility and Screen Recording for Scubadive in System Settings.")
        }
    }

    func execute(_ actions: [[String: Any]]) async throws {
        guard !busy else { throw Failure("The desktop is busy.") }
        let commands = try Self.parse(actions, frame: frame)
        guard let current = frame else { return } // Screenshot only, captured by the caller.
        discard()
        busy = true
        defer { busy = false }
        for command in commands {
            if case .capture = command.input { continue }
            try Self.check(current)
            try await Self.post(command, frame: current)
            try await Task.sleep(for: .milliseconds(90))
        }
    }

    private static func post(_ command: Command, frame: Frame) async throws {
        let failure = Failure("Couldn’t create a desktop input event.")
        func press(_ code: CGKeyCode, text: String? = nil) throws {
            guard let down = CGEvent(keyboardEventSource: nil, virtualKey: code, keyDown: true),
                  let up = CGEvent(keyboardEventSource: nil, virtualKey: code, keyDown: false) else { throw failure }
            for event in [down, up] {
                event.flags = command.flags
                if let text {
                    let units = Array(text.utf16)
                    event.keyboardSetUnicodeString(stringLength: units.count, unicodeString: units)
                }
                // Never send text to another process if focus changes mid-event.
                event.postToPid(frame.desktop.front)
            }
        }
        switch command.input {
        case .capture: return
        case .key(let code): try press(code)
        case .text(let text):
            for character in text {
                try check(frame)
                try press(0, text: String(character))
                try await Task.sleep(for: .milliseconds(5))
            }
        case .move, .click, .scroll:
            guard let point = command.point else { throw failure }
            // Own windows are absent from the model's screenshot.
            let local = CGPoint(x: point.x, y: frame.desktop.bounds.height - point.y)
            guard !NSApp.windows.contains(where: { $0.isVisible && !$0.ignoresMouseEvents && $0.frame.contains(local) })
            else { throw Failure("Move the Scubadive window away from the target first.") }
            func mouse(_ type: CGEventType, _ button: CGMouseButton) throws -> CGEvent {
                guard let event = CGEvent(mouseEventSource: nil, mouseType: type,
                                          mouseCursorPosition: point, mouseButton: button) else { throw failure }
                event.flags = command.flags
                return event
            }
            switch command.input {
            case .click(let button, let count):
                for i in 1...count {
                    let down = try mouse(button == .left ? .leftMouseDown : .rightMouseDown, button)
                    let up = try mouse(button == .left ? .leftMouseUp : .rightMouseUp, button)
                    for event in [down, up] {
                        event.setIntegerValueField(.mouseEventClickState, value: Int64(i))
                        event.post(tap: .cghidEventTap)
                    }
                }
            case .move: try mouse(.mouseMoved, .left).post(tap: .cghidEventTap)
            case .scroll(let x, let y):
                guard let event = CGEvent(scrollWheelEvent2Source: nil, units: .pixel,
                                          wheelCount: 2, wheel1: -y, wheel2: -x, wheel3: 0) else { throw failure }
                event.flags = command.flags
                event.location = point
                event.post(tap: .cghidEventTap)
            default: break
            }
        }
    }

    static func selfTest() throws {
        let mock = Desktop(display: 1, bounds: CGRect(x: 0, y: 0, width: 2880, height: 1800),
                           pixelsWide: 5760, pixelsHigh: 3600, front: 123)
        let frame = Frame(desktop: mock, width: 1440, height: 900, taken: .now)
        let click: [String: Any] = ["type": "click", "x": 20, "y": 30, "button": "left"]
        let valid = try parse([click, ["type":"keypress", "keys":["CMD","a"]],
                              ["type":"type", "text":"Hello"], ["type":"screenshot"]], frame: frame)
        let expired = Frame(desktop: mock, width: 1440, height: 900, taken: .now.advanced(by: .seconds(-21)))
        guard (try? check(expired)) == nil,
              frame.taken.duration(to: frame.expires) == .seconds(20),
              frame.relative(frame.location(720, 450)) == CGPoint(x: 0.5, y: 0.5),
              numbered(valid).hasPrefix("1. Left click at (20, 30)\n2. Press Command + a\n"),
              valid.first?.point == CGPoint(x: 40, y: 60),
              valid.map(\.label) == ["Left click at (20, 30)", "Press Command + a", "Type \"Hello\"", "Capture primary screen"],
              (try? parse([click], frame: nil)) == nil,
              (try? parse(Array(repeating: click, count: 9), frame: frame)) == nil else {
            throw Failure("Desktop command validation failed.")
        }
        let invalid: [[String: Any]] = [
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
