
extension LiveHistory {
    // No disk writes, Keychain access or real conversation data.
    fileprivate static func sample() -> LiveHistory {
        let folder = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        let history = LiveHistory(directory: folder, keyProvider: { _ in fatalError("Unexpected write") })
        let date = Date(timeIntervalSince1970: 1781516460)
        history.sessions = [Record(started: date, ended: date.addingTimeInterval(32),
                                   mode: "Mac + screen", outcome: "Ended", events: [
            Entry(time: date, kind: .session, text: "Connected"),
            Entry(time: date.addingTimeInterval(4), kind: .user, text: "Make a packing list for a weekend by the sea."),
            Entry(time: date.addingTimeInterval(9), kind: .action, text: "Updated Canvas"),
            Entry(time: date.addingTimeInterval(12), kind: .assistant, text: "Your checklist is on Canvas."),
            Entry(time: date.addingTimeInterval(20), kind: .user, text: "Add a reminder to charge the camera."),
            Entry(time: date.addingTimeInterval(23), kind: .assistant, text: "Added it to the list.")
        ])]
        return history
    }
}
