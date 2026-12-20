import AppKit
import ApplicationServices
import Carbon.HIToolbox
import CryptoKit

/// One approval permits one replacement in the same foreground editor.
/// Existing document contents stay local and are discarded after hashing.
@MainActor final class LiveWriting {
    private struct Failure: LocalizedError {
        let message: String
        init(_ message: String) { self.message = message }
        var errorDescription: String? { message }
    }

    // Only known native writing apps. A terminal, browser, automation app or
    // IDE can expose an apparently ordinary text area as a command prompt.
    private static let editors = [
        "com.apple.TextEdit": "TextEdit", "com.apple.Notes": "Notes",
        "com.apple.iWork.Pages": "Pages", "com.apple.mail": "Mail",
        "com.apple.MobileSMS": "Messages", "com.apple.Stickies": "Stickies",
        "com.apple.journal": "Journal", "com.apple.freeform": "Freeform",
        "com.microsoft.Word": "Word", "net.shinyfrog.bear": "Bear",
        "com.metaclassy.byword": "Byword", "pro.writer.mac": "iA Writer"
    ]

    private struct Target {
        let pid: pid_t
        let app: String
        let window: AXUIElement
        let field: AXUIElement
        let selection: NSRange
        let replaced: Int
        let before: SHA256.Digest
        let after: SHA256.Digest
    }

    let title: String
    let detail: String
    // A blank Notes editor is distinct from an existing (possibly shared) note.
    var isPlainInsertion: Bool { target.app == "TextEdit" && target.selection.length == 0 }
    var isHandsFreeInsertion: Bool {
        target.selection.length == 0 && (["TextEdit", "Stickies", "Byword", "iA Writer"].contains(target.app)
            || (target.app == "Notes" && target.before == SHA256.hash(data: Data())))
    }
    private let target: Target
    private let text: String
    private let expiry = ContinuousClock.Instant.now.advanced(by: .seconds(90))
    private var spent = false

    private init(_ text: String, _ target: Target) {
        self.target = target
        self.text = text
        title = target.replaced == 0 ? "Insert text in \(target.app)?" : "Replace selection in \(target.app)?"
        let action = target.replaced == 0 ? "At the cursor" : "Replacing \(target.replaced) selected characters"
        detail = "\(action) · \(text.count) new characters\n\n" + text
    }

    static func valid(_ text: String) -> Bool {
        guard text.utf8.count <= 6000,
              text.unicodeScalars.contains(where: {
                  !$0.properties.isWhitespace && !$0.properties.isDefaultIgnorableCodePoint
              }) else { return false }
        // Accept literal newlines and emoji joiners. Reject control sequences,
        // bidi overrides and invisible formatting that would obscure a review.
        return text.unicodeScalars.allSatisfy { scalar in
            if scalar.value == 10 || scalar.value == 0x200D || scalar.value == 0x200C { return true }
            switch scalar.properties.generalCategory {
            case .control, .format, .lineSeparator, .paragraphSeparator: return false
            default: return true
            }
        }
    }

    private static func attribute(_ element: AXUIElement, _ name: String) -> CFTypeRef? {
        var value: CFTypeRef?
        guard AXUIElementCopyAttributeValue(element, name as CFString, &value) == .success else { return nil }
        return value
    }

    private static func element(_ owner: AXUIElement, _ name: String, _ pid: pid_t) -> AXUIElement? {
        guard let raw = attribute(owner, name), CFGetTypeID(raw) == AXUIElementGetTypeID() else { return nil }
        let result = raw as! AXUIElement
        var ownerPID: pid_t = 0
        guard AXUIElementGetPid(result, &ownerPID) == .success, ownerPID == pid else { return nil }
        return result
    }

    private static func selection(_ field: AXUIElement) -> NSRange? {
        guard let raw = attribute(field, kAXSelectedTextRangeAttribute),
              CFGetTypeID(raw) == AXValueGetTypeID() else { return nil }
        let value = raw as! AXValue
        var range = CFRange(location: 0, length: 0)
        guard AXValueGetType(value) == .cfRange, AXValueGetValue(value, .cfRange, &range),
              range.location >= 0, range.length >= 0 else { return nil }
        return NSRange(location: range.location, length: range.length)
    }

    private static func editable(_ field: AXUIElement) -> Bool {
        // Text fields also represent passwords, search boxes and commands.
        // Narrow the surface to ordinary multi-line editor controls.
        guard attribute(field, kAXRoleAttribute) as? String == kAXTextAreaRole,
              attribute(field, kAXFocusedAttribute) as? Bool == true else { return false }
        // TextEdit omits AXEnabled on its AXTextArea. Still require a
        // writable selection below and reject disabled or unreadable controls.
        var enabled: CFTypeRef?
        let status = AXUIElementCopyAttributeValue(field, kAXEnabledAttribute as CFString, &enabled)
        guard status == .attributeUnsupported || (status == .success && enabled as? Bool == true) else { return false }
        for name in [kAXSubroleAttribute, "AXProtectedContent"] {
            var value: CFTypeRef?
            let status = AXUIElementCopyAttributeValue(field, name as CFString, &value)
            if status == .attributeUnsupported || status == .noValue { continue }
            guard status == .success, name == "AXProtectedContent", value as? Bool == false else { return false }
        }
        var writable: DarwinBoolean = false
        return AXUIElementIsAttributeSettable(field, kAXSelectedTextAttribute as CFString, &writable) == .success
            && writable.boolValue
    }

    private static func foreground() -> NSRunningApplication? {
        let display = CGMainDisplayID()
        guard AXIsProcessTrusted(), !IsSecureEventInputEnabled(),
              let state = CGSessionCopyCurrentDictionary() as? [String: Any],
              state[kCGSessionOnConsoleKey] as? Bool == true,
              state["CGSSessionScreenIsLocked"] as? Bool != true,
              CGDisplayIsActive(display) != 0, CGDisplayIsAsleep(display) == 0,
              let app = NSWorkspace.shared.frontmostApplication, app.isActive, !app.isTerminated,
              app.processIdentifier != getpid() else { return nil }
        return app
    }

    private static func replacement(_ value: String, _ selection: NSRange, _ text: String) -> (String, Int)? {
        let size = value.utf16.count
        guard size <= 1_000_000, selection.location >= 0, selection.location <= size,
              selection.length >= 0, selection.length <= size - selection.location,
              let range = Range(selection, in: value),
              value.indices.contains(range.lowerBound) || range.lowerBound == value.endIndex,
              value.indices.contains(range.upperBound) || range.upperBound == value.endIndex,
              NSRange(range, in: value) == selection else { return nil }
        return (value.replacingCharacters(in: range, with: text), value[range].count)
    }

    // Notes returns kAXErrorNoValue for an empty document. A missing
    // attribute or a failed AX read is never evidence of a blank editor.
    private static func blankNotes(_ app: String, _ status: AXError, _ length: Int?, _ selection: NSRange) -> Bool {
        app == "Notes" && status == .noValue && length == 0 && selection == NSRange(location: 0, length: 0)
    }

    private static func document(_ field: AXUIElement, _ app: String, _ range: NSRange) -> String? {
        var raw: CFTypeRef?
        let status = AXUIElementCopyAttributeValue(field, kAXValueAttribute as CFString, &raw)
        if status == .success { return raw as? String }
        let length = attribute(field, kAXNumberOfCharactersAttribute) as? Int
        return blankNotes(app, status, length, range) ? "" : nil
    }

    private static func capture(_ text: String) throws -> Target {
        guard let app = foreground(), let id = app.bundleIdentifier, let name = editors[id] else {
            throw Failure("Focus a document in a supported writing app such as TextEdit or Notes.")
        }
        let pid = app.processIdentifier
        let root = AXUIElementCreateApplication(pid)
        AXUIElementSetMessagingTimeout(root, 0.4)
        guard let window = element(root, kAXFocusedWindowAttribute, pid),
              let field = element(root, kAXFocusedUIElementAttribute, pid) else {
            throw Failure("Click in the document first.")
        }
        AXUIElementSetMessagingTimeout(field, 0.4)
        guard editable(field), let owner = element(field, kAXWindowAttribute, pid), CFEqual(owner, window),
              let range = selection(field),
              let value = document(field, name, range),
              let (updated, count) = replacement(value, range, text),
              foreground()?.processIdentifier == pid else {
            throw Failure("Choose a writable document with a visible text cursor or selection.")
        }
        return Target(pid: pid, app: name, window: window, field: field, selection: range, replaced: count,
                      before: SHA256.hash(data: Data(value.utf8)), after: SHA256.hash(data: Data(updated.utf8)))
    }

    static func prepare(_ text: String) throws -> LiveWriting {
        guard valid(text) else { throw Failure("Use plain text up to 6,000 UTF-8 bytes.") }
        return LiveWriting(text, try capture(text))
    }

    /// False means the write may have happened. Never retry automatically.
    func insert() throws -> Bool {
        guard !spent else { throw Failure("This approval has already been used.") }
        spent = true
        let current = try Self.capture(text)
        guard .now < expiry, current.pid == target.pid, current.app == target.app,
              CFEqual(current.window, target.window), CFEqual(current.field, target.field),
              current.selection == target.selection, current.before == target.before,
              Self.selection(current.field) == target.selection,
              Self.attribute(current.field, kAXFocusedAttribute) as? Bool == true,
              Self.foreground()?.processIdentifier == target.pid else {
            throw Failure("The editor, selection or text changed, or approval expired. Request a new preview.")
        }
        guard AXUIElementSetAttributeValue(current.field, kAXSelectedTextAttribute as CFString, text as CFString) == .success,
              Self.foreground()?.processIdentifier == target.pid, Self.editable(current.field),
              let result = Self.attribute(current.field, kAXValueAttribute) as? String else { return false }
        return SHA256.hash(data: Data(result.utf8)) == target.after
    }

    static func selfTest() throws {
        let original = "A🐋B"
        let selected = NSRange(location: 1, length: 2)
        let draft = "Café\n👩🏽‍💻"
        let replaced = replacement(original, selected, draft)
        let start = NSRange(location: 0, length: 0)
        guard blankNotes("Notes", .noValue, 0, start),
              !blankNotes("Notes", .noValue, nil, start), !blankNotes("Notes", .cannotComplete, 0, start),
              !blankNotes("Notes", .noValue, 1, start), !blankNotes("Notes", .noValue, 0, selected),
              !blankNotes("Mail", .noValue, 0, start), valid(draft), valid("مرحبا"), !valid(" \n"), !valid("\u{200D}"), !valid("\u{1B}"), !valid("a\rb"),
              !valid("ok\u{202E}spoof"), !valid(String(repeating: "界", count: 2001)),
              replaced?.0 == "A" + draft + "B", replaced?.1 == 1,
              replacement(original, NSRange(location: 3, length: 0), "x")?.0 == "A🐋xB",
              replacement(original, NSRange(location: 2, length: 0), "x") == nil,
              replacement(original, NSRange(location: Int.max, length: 1), "x") == nil,
              editors["com.apple.Terminal"] == nil, editors["com.googlecode.iterm2"] == nil
        else { throw Failure("Writing validation failed.") }
    }
}
