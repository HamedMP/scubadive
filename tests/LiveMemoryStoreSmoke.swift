import Foundation
import CryptoKit

@main @MainActor
struct LiveMemoryStoreSmoke {
    static func main() throws {
        let fm = FileManager.default
        let folder = fm.temporaryDirectory.appendingPathComponent(UUID().uuidString, isDirectory: true)
        defer { try? fm.removeItem(at: folder) }
        let secret = SymmetricKey(size: .bits256)
        var clock = Date(timeIntervalSince1970: 1_800_000_000)
        var allowsCreate = [Bool]()
        let store = LiveMemoryStore(directory: folder, keyProvider: { create in
            allowsCreate.append(create)
            return secret
        }, now: { clock })
        let initial = try store.notes()
        let recent = try store.observations()
        precondition(initial.isEmpty && recent.isEmpty && allowsCreate.isEmpty)
        let notes = ["Projectalbatross priorities", "Meeting notes in the private folder"]
        try store.saveNotes(notes)
        try store.observe(app: "ExampleProgram", text: "Open the Westgate case")
        let reopened = LiveMemoryStore(directory: folder, keyProvider: { _ in secret }, now: { clock })
        let recovered = try reopened.notes()
        let first = try reopened.observations()
        precondition(recovered == notes && first.count == 1 && first[0].date == clock)
        precondition(allowsCreate == [true, false])
        let files = try fm.contentsOfDirectory(at: folder, includingPropertiesForKeys: nil)
        precondition(!files.isEmpty)
        for file in files {
            let bytes = try Data(contentsOf: file)
            for word in ["Projectalbatross", "Westgate", "ExampleProgram", "Meeting notes"] {
                precondition(bytes.range(of: Data(word.utf8)) == nil)
            }
        }
        let wrong = LiveMemoryStore(directory: folder, keyProvider: { create in
            precondition(!create)
            return SymmetricKey(size: .bits256)
        })
        precondition((try? wrong.notes()) == nil && (try? wrong.observations()) == nil)
        precondition((try? wrong.saveNotes(["Replacement"])) == nil)
        // The second row fails after the first insert. All prior rows must survive.
        precondition((try? store.saveNotes(["Replacement", String(repeating: "a", count: 16384)])) == nil)
        let unchanged = try store.notes()
        precondition(unchanged == notes)
        clock = clock.addingTimeInterval(60)
        try store.observe(app: "exampleprogram", text: "Open  the westgate case")
        let distinct = try store.observe(app: "Other", text: "Open the Westgate case")
        precondition(distinct.count == 2 && distinct.first?.app == "Other" && distinct.last?.date == clock)
        // Old UI references cannot delete a new replacement.
        try store.forget(first[0].id)
        try store.forget(distinct[0].id)
        let remaining = try store.observations()
        precondition(remaining == [distinct[1]])
        clock = clock.addingTimeInterval(30 * 86400)
        let expired = try store.observations()
        precondition(expired.isEmpty)
        for index in 0...100 { try store.observe(app: "Test", text: "Entry \(index)") }
        let bounded = try store.observations()
        precondition(bounded.count == 100 && bounded.first?.text == "Entry 100" && bounded.last?.text == "Entry 1")
        try store.clearObservations()
        let cleared = try reopened.observations()
        let retained = try reopened.notes()
        precondition(cleared.isEmpty && retained == notes)
        try store.saveNotes([])
        let empty = try reopened.notes()
        precondition(empty.isEmpty)
        print("PASS SQLite memory encryption, persistence, rollback, deduplication, deletion, age and capacity limits")
    }
}
