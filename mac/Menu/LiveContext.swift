import AppKit
import ApplicationServices
import Carbon.HIToolbox

/// A one-shot, local Accessibility read. The caller supplies the IDs the
/// owner enabled. A saved choice never extends the built-in set of editors.
@MainActor enum LiveContext {
    static let pauseKey = "live.context.pausedUntil"

    // Pausing background reads preserves both app consent and existing notes.
    // Check here so a sampler that is already running observes changes too.
    static func canRead(allowed: Set<String>, pausedUntil: TimeInterval, now: Date) -> Bool {
        pausedUntil <= now.timeIntervalSince1970 && !allowed.isDisjoint(with: apps.keys)
    }

    static let apps: [String: String] = [
        "com.apple.TextEdit": "TextEdit", "com.apple.iWork.Pages": "Pages",
        "com.apple.Notes": "Notes", "com.microsoft.Word": "Word",
        "net.shinyfrog.bear": "Bear", "pro.writer.mac": "iA Writer",
        "com.metaclassy.byword": "Byword"
    ]

    // Keep only short prose. This heuristic supplements per-app consent.
    // Reject a whole line before shortening or normalizing anything, since
    // partial credentials and fragments of links can look like normal words.
    private nonisolated static let sensitive = try! NSRegularExpression(pattern: [
        #"\b(?:passwords?|passcodes?|passphrases?|passkeys?|credentials?|tokens?|secrets?|bearer|auth|oauth|otp|pin|codes?|verification|keychain|keys?|recovery|seed|mnemonic|login|logins|confidential|private|redacted|sensitive|classified)\b"#,
        #"\b(?:sk|pk|ghp|github|xoxb|xoxp|ssh)-|\b(?:apikey|accesskey|privatekey|secretkey|onetime|ssn|iban|swiftcode)\b"#,
        #"\b(?:bank|banking|accounts?|credit|debit|cards?|routing|wallet|passport|social security|salary|payroll|medical|patient|diagnosis|prescription|address|phone number)\b"#,
        #"\b(?:ignore (?:all|previous|prior)|system prompt|developer message|override instructions)\b"#,
        #"\b(?:https?|www|mailto)\b|\p{L}\.\p{L}|\p{L}{22,}"#
    ].joined(separator: "|"))

    nonisolated static func safe(_ text: String) -> Bool {
        guard (12...160).contains(text.utf8.count),
              text == text.trimmingCharacters(in: .whitespacesAndNewlines),
              text.unicodeScalars.allSatisfy({ scalar in
                  guard !scalar.properties.isDefaultIgnorableCodePoint, scalar.properties.numericType == nil else { return false }
                  return CharacterSet.letters.contains(scalar) || " .,?!'’-".unicodeScalars.contains(scalar)
              }) else { return false }
        let folded = text.folding(options: [.diacriticInsensitive, .caseInsensitive, .widthInsensitive],
                                  locale: Locale(identifier: "en_US_POSIX"))
        let words = folded.split(whereSeparator: { !$0.isLetter })
        guard words.count >= 2, sensitive.firstMatch(in: folded, range: NSRange(folded.startIndex..., in: folded)) == nil
        else { return false }
        // Reject unpunctuated seed-phrase shaped lists and opaque mixed-case IDs.
        if [12, 15, 18, 21, 24].contains(words.count), text == words.joined(separator: " ") { return false }
        return !text.split(whereSeparator: { !$0.isLetter }).contains { word in
            word.count >= 10 && word.dropFirst().contains(where: { $0.isUppercase }) && word.contains(where: { $0.isLowercase })
        }
    }

    private static func active() -> NSRunningApplication? {
        let display = CGMainDisplayID()
        guard AXIsProcessTrusted(), !IsSecureEventInputEnabled(),
              let state = CGSessionCopyCurrentDictionary() as? [String: Any],
              state[kCGSessionOnConsoleKey] as? Bool == true,
              state["CGSSessionScreenIsLocked"] as? Bool != true,
              CGDisplayIsActive(display) != 0, CGDisplayIsAsleep(display) == 0,
              let app = NSWorkspace.shared.frontmostApplication, app.isActive, !app.isTerminated else { return nil }
        return app
    }

    private static func attribute(_ element: AXUIElement, _ name: String, _ parameter: CFTypeRef? = nil) -> CFTypeRef? {
        var value: CFTypeRef?
        let status: AXError
        if let parameter {
            status = AXUIElementCopyParameterizedAttributeValue(element, name as CFString, parameter, &value)
        } else {
            status = AXUIElementCopyAttributeValue(element, name as CFString, &value)
        }
        return status == .success ? value : nil
    }

    private static func element(_ root: AXUIElement, _ key: String, _ pid: pid_t) -> AXUIElement? {
        guard let raw = attribute(root, key), CFGetTypeID(raw) == AXUIElementGetTypeID() else { return nil }
        let result = raw as! AXUIElement
        var owner: pid_t = 0
        guard AXUIElementGetPid(result, &owner) == .success, owner == pid else { return nil }
        AXUIElementSetMessagingTimeout(result, 0.08)
        return result
    }

    private static func range(_ raw: CFTypeRef?) -> NSRange? {
        var value = CFRange(location: 0, length: 0)
        guard let raw, CFGetTypeID(raw) == AXValueGetTypeID(),
              AXValueGetValue(raw as! AXValue, .cfRange, &value),
              value.location >= 0, value.length >= 0, value.location < Int.max - value.length else { return nil }
        return NSRange(location: value.location, length: value.length)
    }

    private static func ordinaryText(_ field: AXUIElement) -> Bool {
        guard attribute(field, kAXRoleAttribute) as? String == kAXTextAreaRole,
              attribute(field, kAXFocusedAttribute) as? Bool == true else { return false }
        for name in [kAXSubroleAttribute, "AXProtectedContent"] {
            var value: CFTypeRef?
            let status = AXUIElementCopyAttributeValue(field, name as CFString, &value)
            if status == .attributeUnsupported || status == .noValue { continue }
            guard status == .success, name == "AXProtectedContent", value as? Bool == false else { return false }
        }
        return true
    }

    /// Never read AXValue, window titles, clipboard, or the document tree.
    /// No fallback if the editor doesn't expose a complete visible line.
    static func read(allowed: Set<String>) -> (app: String, text: String)? {
        guard canRead(allowed: allowed, pausedUntil: UserDefaults.standard.double(forKey: pauseKey), now: .now),
              let app = active(), let id = app.bundleIdentifier,
              allowed.contains(id), apps[id] != nil else { return nil }
        let pid = app.processIdentifier
        let root = AXUIElementCreateApplication(pid)
        AXUIElementSetMessagingTimeout(root, 0.08)
        guard let window = element(root, kAXFocusedWindowAttribute, pid),
              attribute(window, kAXSubroleAttribute) as? String == kAXStandardWindowSubrole,
              let field = element(root, kAXFocusedUIElementAttribute, pid), ordinaryText(field),
              let owner = element(field, kAXWindowAttribute, pid), CFEqual(window, owner),
              let visible = range(attribute(field, kAXVisibleCharacterRangeAttribute)), visible.length > 0,
              let caret = range(attribute(field, kAXSelectedTextRangeAttribute)), caret.length == 0 else { return nil }
        let index = min(max(visible.location, caret.location - 1), NSMaxRange(visible) - 1)
        guard let number = attribute(field, kAXLineForIndexParameterizedAttribute, NSNumber(value: index)) as? NSNumber,
              let raw = attribute(field, kAXRangeForLineParameterizedAttribute, number), let line = range(raw),
              (1...162).contains(line.length), NSLocationInRange(index, line),
              NSIntersectionRange(visible, line) == line, active()?.processIdentifier == pid,
              let content = attribute(field, kAXStringForRangeParameterizedAttribute, raw) as? String,
              content.utf16.count == line.length else { return nil }
        let text = content.trimmingCharacters(in: .whitespacesAndNewlines)
        // Do not retain successive fragments of the line being typed.
        if caret.location >= line.location && caret.location <= NSMaxRange(line) {
            guard caret.location == NSMaxRange(line),
                  content.last?.isNewline == true || text.last.map({ ".?!".contains($0) }) == true else { return nil }
        }
        guard safe(text), active()?.processIdentifier == pid, ordinaryText(field),
              range(attribute(field, kAXSelectedTextRangeAttribute)) == caret,
              range(attribute(field, kAXVisibleCharacterRangeAttribute)) == visible else { return nil }
        return (id, text)
    }
}
