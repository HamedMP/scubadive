import Foundation

// No real documents, network, running Shortcuts or Apple account required.
@main struct LiveDirectSmoke {
    typealias JSON = LiveDirect.JSON

    static func main() async throws {
        for tool in [LiveDirect.tool, LiveDirect.phoneTool] {
            precondition(JSONSerialization.isValidJSONObject(tool))
            precondition(tool["name"] as? String == "mac_direct" && tool["strict"] as? Bool == true)
        }
        let params = LiveDirect.phoneTool["parameters"] as! JSON
        let properties = params["properties"] as! JSON
        let actions = (properties["action"] as! JSON)["enum"] as! [String]
        precondition(properties.count == 1 && Set(actions) == ["free_space", "battery", "macos_version", "time", "wifi_name"])
        for action in actions {
            let request = LiveDirect(["action": action])!
            precondition(request.availableFromPhone && request.reviewDetail == nil)
            precondition(LiveDirect(["action": action, "folder": "", "text": ""]) != nil)
            precondition(LiveDirect(["action": action, "text": "run another task"]) == nil)
            precondition(LiveDirect(["action": action, "folder": "Desktop"]) == nil)
            precondition(LiveDirect(["action": action, "extra": true]) == nil)
            if let key = ["free_space": "free_bytes", "macos_version": "macos", "time": "mac_time"][action] {
                let result = try await request.run()
                precondition(result[key] != nil && JSONSerialization.isValidJSONObject(result))
            }
        }

        precondition(LiveDirect(["action": "shell"]) == nil)
        precondition(LiveDirect(["action": "run_shortcut", "text": NSNull()]) == nil)
        for text in ["", "-o", " --help", "a\nrun", "a\u{202e}b", "a\u{0}b", "$(date)", "A;B",
                     "../Library", "/tmp/file", "cat | grep", String(repeating: "A", count: 97)] {
            precondition(LiveDirect(["action": "run_shortcut", "text": text]) == nil)
            if !text.isEmpty { precondition(files("Desktop", text) == nil) }
        }
        for folder in ["", "Library", "/tmp", "../Documents", "documents", "Downloads/Bank"] {
            precondition(files(folder, "file") == nil)
        }
        for request in [LiveDirect(["action": "run_shortcut", "text": "My Morning Routine"])!, files("Downloads", "chart")!] {
            precondition(request.reviewDetail != nil && !request.availableFromPhone)
            let denied = try await request.run()
            precondition(denied["approved"] as? Bool == false)
        }
        try checkFiles()
        print("PASS direct Mac facts, phone scope, local approval, argument filters and bounded filename search")
    }

    private static func files(_ folder: String, _ text: String) -> LiveDirect? {
        LiveDirect(["action": "find_files", "folder": folder, "text": text])
    }

    private static func checkFiles() throws {
        let fm = FileManager.default
        let home = fm.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        let documents = home.appendingPathComponent("Documents")
        let nested = documents.appendingPathComponent("Nested.pdf")
        try fm.createDirectory(at: nested, withIntermediateDirectories: true)
        defer { try? fm.removeItem(at: home) }
        for name in ["Notes.pdf", "Bird.jpg", "Nested.pdf/Bird.jpg", ".hidden.txt", "My passwords.txt",
                     "report.key", "Private notes.pdf", "test.sh", "key.pem", "a\nrun.txt"] {
            try Data().write(to: documents.appendingPathComponent(name))
        }
        try fm.createSymbolicLink(at: documents.appendingPathComponent("Link.pdf"),
                                  withDestinationURL: documents.appendingPathComponent("Notes.pdf"))
        try fm.createSymbolicLink(at: home.appendingPathComponent("Desktop"), withDestinationURL: documents)
        let linked = try files("Desktop", "")!.fileResults(home: home)
        precondition(linked["error"] != nil && linked["names"] == nil)
        let listed = try files("Documents", "")!.fileResults(home: home)
        precondition(listed["names"] as? [String] == ["Bird.jpg", "Notes.pdf"] && listed["partial"] as? Bool == false)
        let found = try files("Documents", "nOtEs")!.fileResults(home: home)
        precondition(found["names"] as? [String] == ["Notes.pdf"])
        for i in 1...14 { try Data().write(to: documents.appendingPathComponent("Sample \(i).md")) }
        let bounded = try files("Documents", "Sample")!.fileResults(home: home)
        precondition((bounded["names"] as? [String])?.count == 12 && bounded["partial"] as? Bool == true)
    }
}
