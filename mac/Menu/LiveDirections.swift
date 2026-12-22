import Foundation

/// A narrow grammar for streamed voice input. Only the caller's transcript
/// drives this path. Never parse captions, game content or tool arguments.
struct LiveDirections {
    // Match the entire caller turn, never a rolling caption or a suffix.
    // Keep destinations fixed. No URL, path, or text supplied by the
    // transcript can reach LaunchServices through this shortcut.
    enum Shortcut: String {
        case notes, newNote, switchApp, clickHere, browser, google, storage, open2048, nextTab, previousTab, optionDown, optionUp
        case hoverLeft, hoverRight, hoverBottom, hoverTop

        var hover: [String: Any]? {
            let point: (Int, Int)
            switch self {
            case .hoverLeft: point = (0, 500)
            case .hoverRight: point = (999, 500)
            case .hoverBottom: point = (500, 999)
            case .hoverTop: point = (500, 0)
            default: return nil
            }
            return ["type": "hover", "x": point.0, "y": point.1]
        }

        var tab: Bool { [.nextTab, .previousTab, .optionDown, .optionUp].contains(self) }

        init?(_ text: String) {
            var phrase = text.lowercased().replacingOccurrences(of: "’", with: "'")
                .trimmingCharacters(in: CharacterSet.whitespacesAndNewlines.union(CharacterSet(charactersIn: "?.!")))
                .split(whereSeparator: { $0.isWhitespace || $0 == "," }).joined(separator: " ")
            // Only discard standalone fillers at the start. Never search for
            // an imperative inside a negation, quotation or longer request.
            phrase = phrase.replacingOccurrences(
                of: #"^(?:(?:okay|ok|hi|cool|awesome|uh|um)(?:\s*[.!]+\s*|\s+))+(?:like )?"#,
                with: "", options: .regularExpression)
            for options in [["can you ", "could you ", "would you ", "let's "], ["please "]] {
                if let prefix = options.first(where: { phrase.hasPrefix($0) }) { phrase.removeFirst(prefix.count) }
            }
            if phrase.hasSuffix(" please") { phrase.removeLast(7) }
            if let match = phrase.wholeMatch(of: #/(?:(?:hover (?:at|on|over)|reveal|show) (?:my |the )?(?:hidden )?)(left|right|bottom|top) (?:edge|dock)/#) {
                switch match.1 {
                case "left": self = .hoverLeft
                case "right": self = .hoverRight
                case "bottom": self = .hoverBottom
                default: self = .hoverTop
                }
            } else if phrase.wholeMatch(of: #/(?:open|go to|switch to|bring up) (?:(?:my|the|apple) )?notes(?: app)?/#) != nil {
                self = .notes
            } else if phrase.wholeMatch(of: #/(?:(?:make|open|create|start) (?:a )?)?new note(?: in (?:apple )?notes)?/#) != nil {
                self = .newNote
            } else if phrase.wholeMatch(of: #/(?:press |use |show the application switcher with )?(?:command|cmd)[ +\-]+tab/#) != nil {
                self = .switchApp
            } else if phrase.wholeMatch(of: #/(?:left )?click (?:here|where my (?:mouse|cursor|pointer) is|under (?:my|the) (?:cursor|pointer))/#) != nil {
                self = .clickHere
            } else if phrase.wholeMatch(of: #/(?:(?:go to|switch to|show) (?:the )?)?(?:next|another) (?:browser )?tab/#) != nil {
                self = .nextTab
            } else if phrase.wholeMatch(of: #/(?:(?:go (?:back )?to|switch to|show) (?:the )?)?previous (?:browser )?tab/#) != nil {
                self = .previousTab
            } else if phrase.wholeMatch(of: #/(?:(?:yeah )?do it again |press |use )?(?:(?:command|cmd)[ +\-]+(?:option|alt)|(?:option|alt)[ +\-]+(?:command|cmd))[ +\-]+(?:arrow )?(?:down|up)(?: arrow)?/#) != nil {
                self = phrase.contains("down") ? .optionDown : .optionUp
            } else if phrase.wholeMatch(of: #/(?:open|go to|switch to|bring up) (?:(?:my|the) )?(?:default )?(?:web )?browser/#) != nil {
                self = .browser
            } else if phrase.wholeMatch(of: #/(?:in a new tab )?(?:open|go to) google(?:\.com)?(?: in a new tab)?/#) != nil {
                self = .google
            } else if phrase.wholeMatch(of: #/(?:(?:go (?:back )?to|open) (?:(?:my|the) )?browser and )?(?:open|go to|launch) (?:the )?2048(?: game)?/#) != nil ||
                      phrase.wholeMatch(of: #/(?:go (?:back )?to|open) (?:(?:my|the) )?browser and play 2048(?: game)?/#) != nil {
                self = .open2048
            } else if phrase.wholeMatch(of: #/(?:check |tell me )?how much (?:free |available )?(?:disk space|space|storage) (?:do i have|i have|is left|is available)(?: left)?(?: on (?:my|this) (?:mac|computer|laptop))?/#) != nil || phrase == "check free disk space" {
                self = .storage
            } else { return nil }
        }
    }

    private(set) var revision: UInt64 = 0
    private var overflow = false
    var shortcut: Shortcut? {
        guard !overflow, !alreadyMoved, !blockedUntilPause, emitted == 0 else { return nil }
        return Shortcut(fragments)
    }

    // Do not infer consent from mentioning a game, a model request, or
    // directions the caller is still giving. Match a standalone instruction.
    var requestsAutoplay: Bool {
        guard !overflow, !alreadyMoved, !blockedUntilPause, emitted == 0 else { return false }
        let phrase = fragments.split(whereSeparator: { $0.isWhitespace || ",.!?".contains($0) }).joined(separator: " ")
        return phrase.wholeMatch(of: #/(?:(?:actually|okay|ok|please) )?(?:now )?(?:(?:(?:(?:can|could) )?you )?play (?:it |this |2048 )?for me|you play now|autoplay(?: 2048)?)(?: as fast as you can| please)?/#) != nil
    }

    // Only the explicit destination in the caller's current request can
    // authorize a delegated new tab. Never accept a URL from a web page.
    var currentRequest: String { overflow || alreadyMoved ? "" : fragments }

    private var fragments = ""
    private var emitted = 0
    private var lastEnd: Int?
    private var lastReceipt: ContinuousClock.Instant?
    private var seen = Set<String>()
    private var local = false
    private var ownedDelegations = Set<String>()
    private var delegated = Set<String>()
    private var pendingDecision: String?
    private var alreadyMoved = false
    private var blockedUntilPause = false
    private static let names = ["left", "right", "up", "down"]
    private static let prefixes = ["ok", "okay", "press", "go", "move", "swipe", "play"]
    private static let vocabulary = names + ["and", "then"] + prefixes

    static func gamePage(title: String, url: URL) -> Bool {
        guard ["http", "https"].contains(url.scheme) else { return false }
        let name = title.lowercased().split(whereSeparator: { !$0.isLetter && !$0.isNumber })
        let host = url.host?.lowercased() ?? ""
        return name.first == "2048" || name.prefix(2) == ["play", "2048"] ||
            host == "play2048.co" || host == "www.play2048.co" || host == "2048game.com"
    }

    mutating func receive(_ event: [String: Any], at now: ContinuousClock.Instant = .now) -> [String] {
        guard event["type"] as? String == "session.input_transcript.delta",
              let delta = event["delta"] as? String, !delta.isEmpty else { return [] }
        if let id = event["event_id"] as? String, !id.isEmpty {
            guard seen.count < 8192, seen.insert(id).inserted else { return [] }
        }
        let start = event["start_ms"] as? Int
        let end = event["end_ms"] as? Int
        if let end, let lastEnd, end < lastEnd { return [] }
        let pause: Bool
        if let start, let lastEnd {
            pause = Double(start) - Double(lastEnd) > 650
        } else {
            pause = lastReceipt.map { $0.duration(to: now) > .milliseconds(650) } ?? true
        }
        if pause { release() }
        revision &+= 1
        pendingDecision = event["event_id"] as? String
        lastEnd = end ?? lastEnd
        lastReceipt = now
        guard !overflow, fragments.utf8.count + delta.utf8.count <= 2048 else {
            overflow = true
            local = false
            return []
        }
        // Some providers deliver a word per delta without leading spaces.
        let part = delta.lowercased()
        if Self.names.contains(part), fragments.last?.isLetter == true,
           let previous = fragments.split(separator: " ").last,
           Self.prefixes.contains(String(previous)) || Self.names.contains(String(previous)) {
            fragments += " "
        }
        fragments += part
        // A caller can establish who chooses the moves and give the first
        // direction in the same breath. Do not scan for directions in prose.
        let input = fragments.replacingOccurrences(of: "’", with: "'")
            .replacingOccurrences(of: #"^\s*(?:now[,.]?\s+)?(?:let's play(?: 2048)?|play 2048)(?: it as i'm saying it)?[,.!?]?\s+(?:i(?:'ll)? say the directions?[,.]?\s+)?(?:so\s+)?"#,
                                  with: "", options: .regularExpression)
        let words = input.split(whereSeparator: { $0.isWhitespace || ",.!?".contains($0) })
        var moves: [String] = []
        for (i, word) in words.enumerated() {
            switch word {
            case "left", "right", "up", "down": moves.append(String(word))
            case "bottom" where words.count == 1: moves.append("down")
            case "then" where !moves.isEmpty, "and" where !moves.isEmpty: continue
            case "play" where !moves.isEmpty: continue
            case _ where moves.isEmpty && Self.prefixes.contains(String(word)): continue
            default:
                // Wait for a split word ("ri" + "ght"). An unrelated phrase
                // leaves subsequent requests to normal computer use.
                if i == words.count - 1 && Self.vocabulary.contains(where: { $0.hasPrefix(word) }) { continue }
                local = false
                return []
            }
        }
        guard !blockedUntilPause, moves.count > emitted else { return [] }
        defer { emitted = moves.count }
        return Array(moves.dropFirst(emitted))
    }

    mutating func claim() {
        local = true
        pendingDecision = nil
        alreadyMoved = true
    }

    mutating func invalidateDecision() {
        pendingDecision = nil
        blockedUntilPause = true
    }
    mutating func release() {
        local = false
        alreadyMoved = false
        pendingDecision = nil
        blockedUntilPause = false
        overflow = false
        fragments = ""
        emitted = 0
    }
    var ownsTurn: Bool { local }

    // Remember the delegation even when its tool output arrives after a new
    // utterance. Once accepted locally, an input must never be replayed.
    mutating func retire(_ id: String) {
        ownedDelegations.insert(id)
    }

    mutating func owns(_ event: [String: Any]) -> Bool {
        let creation = event["delegation"] as? [String: Any]
        guard let id = (event["delegation_id"] as? String) ?? (creation?["id"] as? String),
              !id.isEmpty else { return local }
        if !delegated.contains(id) && !ownedDelegations.contains(id) {
            if local { ownedDelegations.insert(id) }
            else { delegated.insert(id) }
        }
        return ownedDelegations.contains(id)
    }

    // Decisions can disambiguate a short, indirect move. Never let a model
    // result invent a key, repeat an exact command or override manual input.
    mutating func decision(_ envelope: [String: Any], at now: ContinuousClock.Instant = .now) -> String? {
        guard !local, !blockedUntilPause, let pendingDecision, !pendingDecision.isEmpty,
              envelope["type"] as? String == "decision.event", envelope["delegation_id"] is NSNull,
              let trigger = envelope["trigger_id"] as? String, !trigger.isEmpty,
              envelope["source_event_type"] as? String == "session.input_transcript.delta",
              envelope["source_event_id"] as? String == pendingDecision,
              let lastReceipt, lastReceipt.duration(to: now) < .seconds(1),
              let event = envelope["event"] as? [String: Any],
              event["type"] as? String == "decision.completed",
              let decision = event["decision"] as? [String: Any],
              let answers = decision["answers"] as? [[String: Any]], answers.count == 1,
              answers[0]["type"] as? String == "choice", answers[0]["name"] as? String == "game_move",
              let choice = answers[0]["choice"] as? String else { return nil }
        self.pendingDecision = nil
        let words = fragments.split(whereSeparator: { !$0.isLetter }).map(String.init)
        guard !alreadyMoved, Self.names.contains(choice), words.count <= 12,
              words.filter(Self.names.contains) == [choice],
              words.contains(where: ["shift","slide","push","move","tap","press","go","swipe"].contains),
              words.allSatisfy(["can","could","would","you","please","let","us","now","just","shift","slide",
                                "push","move","tap","press","go","swipe","it","that","one","the","tiles","to",
                                "arrow","key","left","right","up","down"].contains) else { return nil }
        blockedUntilPause = true
        return choice
    }
}
