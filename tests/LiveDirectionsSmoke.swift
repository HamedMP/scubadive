import Foundation

@main struct LiveDirectionsSmoke {
    static func main() {
        let start = ContinuousClock.now
        let shortcuts: [(String, LiveDirections.Shortcut)] = [
            ("Reveal my right Dock", .hoverRight), ("Hover over the left edge", .hoverLeft),
            ("Show the bottom Dock", .hoverBottom), ("Hover at the top edge", .hoverTop),
            ("Click here", .clickHere), ("Can you click where my mouse is?", .clickHere),
            ("Command+Tab", .switchApp), ("Press cmd tab", .switchApp),
            ("Show the application switcher with command tab", .switchApp),
            ("Create a new note", .newNote), ("Okay, cool .Like open my notes", .notes),
            ("Open Apple Notes", .notes), ("Hi, let's go to my browser", .browser),
            ("Next tab", .nextTab), ("Another tab.", .nextTab), ("Go to the previous tab", .previousTab),
            ("Yeah, do it again, command option down", .optionDown), ("Option Command arrow up", .optionUp),
            ("Open 2048", .open2048), ("Let's go back to browser and play 2048 game", .open2048),
            ("Cool. Awesome. Uh, let's go to 2048 game ", .open2048),
            ("Okay! Um, could you open my browser?", .browser),
            ("Can you open my browser?", .browser), ("Go to my browser.", .browser),
            ("Okay, let’s in a new tab open Google", .google),
            ("Can you check how much free space I have on this computer?", .storage)
        ]
        for (phrase, expected) in shortcuts {
            for i in 1..<phrase.count {
                var stream = LiveDirections()
                for fragment in [phrase.prefix(i), phrase.dropFirst(i)] {
                    _ = stream.receive(["type":"session.input_transcript.delta", "delta":String(fragment)], at: start)
                }
                precondition(stream.shortcut == expected)
                _ = stream.receive(["type":"session.input_transcript.delta", "delta":" and do something else"], at: start)
                precondition(stream.shortcut == nil)
            }
        }
        for phrase in ["click here twice", "do not click here", "click here and buy", "don’t press command tab", "type command tab", "command tab twice", "Cool. Awesome. Uh, don't open 2048", "Cool. Say open my browser", "Uh, open 2048 and close it", "Open it",
                       "don't press command option down", "do not switch to the next tab", "command option up or down", "play 2048 for me", "open 2048 cheats", "don't open my browser", "open Google Docs", "open google.com.evil",
                       "don't create a new note", "open my notes about taxes", "create a new note titled abc", "say open my browser", "open my browser then quit", "what if I open my browser?"] {
            precondition(LiveDirections.Shortcut(phrase) == nil)
        }
        var pending = LiveDirections()
        _ = pending.receive(["type":"session.input_transcript.delta", "delta":"Open Google", "event_id":"one"], at:start)
        let revision = pending.revision
        _ = pending.receive(["type":"session.input_transcript.delta", "delta":"Open Google", "event_id":"one"], at:start)
        precondition(pending.revision == revision && pending.shortcut == .google)
        pending.invalidateDecision()
        precondition(pending.shortcut == nil)
        precondition(!pending.owns(["delegation_id":"slow"]))
        pending.retire("slow")
        pending.release()
        precondition(pending.owns(["delegation_id":"slow"]) && !pending.owns(["delegation_id":"next"]))
        var route = LiveDirections()
        func accept(_ delta: String, _ id: String, _ ms: Int) -> [String] {
            route.receive(["type": "session.input_transcript.delta", "delta": delta,
                           "start_ms": ms, "end_ms": ms + 50, "event_id": id],
                          at: start.advanced(by: .milliseconds(ms)))
        }
        precondition(accept("Ri", "a", 0).isEmpty)
        precondition(accept("ght, l", "b", 50) == ["right"])
        precondition(!route.owns(["type":"session.delegation.created", "delegation":["id":"older"]]))
        route.claim()
        precondition(!route.owns(["type":"response.event", "delegation_id":"older"]))
        precondition(accept("eft, right, right.", "c", 100) == ["left","right","right"])
        precondition(accept("eft, right, right.", "c", 100).isEmpty)
        precondition(accept(" Down", "d", 150) == ["down"])
        precondition(accept("down", "e", 200) == ["down"])
        precondition(accept("right", "out-of-order", 90).isEmpty)
        precondition(route.owns(["type":"session.delegation.created","delegation":["id":"game"]]))
        precondition(accept("Please open Notes", "next", 1200).isEmpty)
        precondition(!route.owns(["delegation_id": "other"]))
        precondition(route.owns(["type":"session.delegation.created","delegation":["id":"game"]]))
        precondition(route.receive(["type":"session.output_transcript.delta", "delta":"left"]).isEmpty)
        precondition(accept("Press left and then up!", "f", 2000) == ["left","up"])
        precondition(accept("Right now, open settings", "g", 3000).isEmpty)
        precondition(accept("Type left, right, right", "h", 4000).isEmpty)
        precondition(accept("stop", "i", 5000).isEmpty)
        precondition(accept("Okay, left.", "game1", 6000) == ["left"])
        precondition(accept("Up.", "game2", 11200) == ["up"])
        precondition(accept("Right, left.", "game3", 18000) == ["right", "left"])
        precondition(accept("You play now.", "auto", 28200).isEmpty)
        precondition(accept("Play right.", "play", 30000) == ["right"])
        precondition(accept("Play ", "split1", 32000).isEmpty)
        precondition(accept("ri", "split2", 32100).isEmpty)
        precondition(accept("ght, play left.", "split3", 32200) == ["right","left"])
        precondition(accept("Let's play, I say the direction, so right", "intro", 34000) == ["right"])
        precondition(accept("Don't play right", "negative", 36000).isEmpty)
        precondition(accept("Play this for me", "automatic", 38000).isEmpty)
        precondition(accept("Play", "nospace1", 40000).isEmpty)
        precondition(accept("right", "nospace2", 40100) == ["right"])
        let url = URL(string:"https://example.org/")!
        precondition(LiveDirections.gamePage(title:"2048 — Browser", url:url))
        precondition(LiveDirections.gamePage(title:"Play 2048", url:url))
        precondition(LiveDirections.gamePage(title:"", url:URL(string:"https://play2048.co/")!))
        precondition(!LiveDirections.gamePage(title:"Search results for 2048", url:url))
        precondition(!LiveDirections.gamePage(title:"2048", url:URL(fileURLWithPath:"/tmp/2048")))
        // Check every possible split point, including inside the repeated word.
        let phrase = "Left, right, right, up and down."
        for split in 0...phrase.count {
            var stream = LiveDirections()
            let actual = [String(phrase.prefix(split)), String(phrase.dropFirst(split))].flatMap {
                stream.receive(["type":"session.input_transcript.delta", "delta":$0])
            }
            precondition(actual == ["left","right","right","up","down"], "Split at \(split)")
        }
        precondition(LiveDirections.Shortcut("Don't reveal my right Dock") == nil)
        precondition(LiveDirections.Shortcut("Check which apps are on the right Dock") == nil)
        precondition(LiveDirections.Shortcut.hoverRight.hover?["x"] as? Int == 999)
        for phrase in ["Now you play it for me as fast as you can", "Now you play it for me"] {
            var stream = LiveDirections()
            _ = stream.receive(["type":"session.input_transcript.delta", "delta":phrase])
            precondition(stream.requestsAutoplay)
        }
        for (phrase, expected) in [("Now, let's play it as I'm saying it. So play right", ["right"]),
                                   ("bottom", ["down"]), ("bottom left corner", [])] {
            var stream = LiveDirections()
            precondition(stream.receive(["type":"session.input_transcript.delta","delta":phrase]) == expected)
        }
        let intro = "Let’s play 2048. Go left, up, right, down."
        let auto = "Actually, play it for me as fast as you can."
        for phrase in [intro, auto] {
            for split in 0...phrase.count {
                var stream = LiveDirections()
                let result = [phrase.prefix(split), phrase.dropFirst(split)].flatMap {
                    stream.receive(["type":"session.input_transcript.delta", "delta":String($0)])
                }
                precondition(result == (phrase == intro ? ["left","up","right","down"] : []))
                precondition(stream.requestsAutoplay == (phrase == auto))
                stream.invalidateDecision()
                precondition(!stream.requestsAutoplay)
            }
        }
        for phrase in ["Let’s play 2048", "do not play it for me", "play it for me but wait",
                       "Stop playing", "I said play it for me", "let’s play 2048. Don’t move left"] {
            var stream = LiveDirections()
            precondition(stream.receive(["type":"session.input_transcript.delta", "delta":phrase]).isEmpty)
            precondition(!stream.requestsAutoplay)
        }
        var decisions = LiveDirections()
        func indirect(_ id: String, _ phrase: String = "Could you slide it to the left?") {
            let keys = decisions.receive(["type":"session.input_transcript.delta", "event_id":id,
                "delta":phrase], at:start)
            precondition(keys.isEmpty)
        }
        func result(_ id: String, _ choice: String = "left") -> [String:Any] {
            ["type":"decision.event","delegation_id":NSNull(),"trigger_id":"voice",
             "source_event_type":"session.input_transcript.delta","source_event_id":id,
             "event":["type":"decision.completed","decision":["answers":[
                ["type":"choice","name":"game_move","choice":choice]]]] as [String:Any]]
        }
        indirect("a")
        indirect("b", " please")
        precondition(decisions.decision(result("a"),at:start) == nil)
        precondition(decisions.decision(result("b"),at:start) == "left")
        precondition(decisions.decision(result("b"),at:start) == nil)
        decisions.release()
        indirect("c")
        precondition(decisions.decision(result("c","right"),at:start) == nil)
        decisions.release()
        indirect("d","Do not slide left")
        precondition(decisions.decision(result("d"),at:start) == nil)
        decisions.release()
        indirect("e")
        precondition(decisions.decision(result("e"),at:start.advanced(by:.seconds(2))) == nil)
        decisions.release()
        indirect("f")
        decisions.invalidateDecision()
        precondition(decisions.decision(result("f"),at:start) == nil)
        print("PASS browser and storage shortcuts, every split, negation, takeover and late replay")
        print("PASS Decisions trigger matching, correction, expiry, takeover and replay")
        print("PASS spoken arrows, repeats, fragment splits, non-commands, game scope and late replay")
    }
}
