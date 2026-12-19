import Foundation
import CryptoKit
import LocalAuthentication
import Security
import SQLite3
import Darwin

/// SQLite sees only row IDs, record type and sealed bytes. App names, dates
/// and text stay together inside each authenticated record. The small bounded
/// observation set lets us expire and deduplicate without a plaintext index.
@MainActor final class LiveMemoryStore {
    static let shared = LiveMemoryStore()
    struct Observation: Codable, Identifiable, Equatable {
        let id: Int64
        let app: String
        let text: String
        let date: Date
    }

    private enum Failure: Error { case keyUnavailable, storage, invalid }
    private enum Kind: Int { case note = 1, observation = 2 }
    private let folder: URL
    private let getKey: (Bool) throws -> SymmetricKey
    private let now: () -> Date
    private var file: URL { folder.appendingPathComponent("memory.sqlite3") }

    init(directory: URL? = nil, keyProvider: ((Bool) throws -> SymmetricKey)? = nil,
         now: @escaping () -> Date = Date.init) {
        folder = directory ?? FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask)[0]
            .appendingPathComponent("Scubadive/Memory", isDirectory: true)
        getKey = keyProvider ?? { try LiveMemoryStore.memoryKey(create: $0) }
        self.now = now
    }

    private static func memoryKey(create: Bool) throws -> SymmetricKey {
        let query: [String: Any] = [
            kSecClass as String: kSecClassGenericPassword,
            kSecAttrService as String: "dev.scubadive.menu.memory",
            kSecAttrAccount as String: "local-aes-v1",
            kSecAttrSynchronizable as String: false
        ]
        let context = LAContext()
        context.interactionNotAllowed = true
        var read = query
        read[kSecUseAuthenticationContext as String] = context
        read[kSecReturnData as String] = true
        var item: CFTypeRef?
        let status = SecItemCopyMatching(read as CFDictionary, &item)
        if status == errSecSuccess, let bytes = item as? Data, bytes.count == 32 {
            return SymmetricKey(data: bytes)
        }
        guard create, status == errSecItemNotFound else { throw Failure.keyUnavailable }
        let fresh = SymmetricKey(size: .bits256)
        var record = query
        record[kSecValueData as String] = fresh.withUnsafeBytes { Data($0) }
        record[kSecAttrAccessible as String] = kSecAttrAccessibleWhenUnlockedThisDeviceOnly
        record[kSecAttrLabel as String] = "Scubadive private memory"
        guard SecItemAdd(record as CFDictionary, nil) == errSecSuccess else { throw Failure.keyUnavailable }
        return fresh
    }

    private func execute(_ db: OpaquePointer, _ sql: String) throws {
        guard sqlite3_exec(db, sql, nil, nil, nil) == SQLITE_OK else { throw Failure.storage }
    }

    private func statement<T>(_ db: OpaquePointer, _ sql: String, _ body: (OpaquePointer) throws -> T) throws -> T {
        var handle: OpaquePointer?
        guard sqlite3_prepare_v2(db, sql, -1, &handle, nil) == SQLITE_OK, let handle else { throw Failure.storage }
        defer { sqlite3_finalize(handle) }
        return try body(handle)
    }

    private func transaction<T>(_ body: (OpaquePointer) throws -> T) throws -> T {
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true,
                                                attributes: [.posixPermissions: 0o700])
        // macOS temporary directories often start with the /var symlink.
        // Resolve only the directory and keep SQLite's no-follow check on the file.
        guard let directory = realpath(folder.path, nil) else { throw Failure.storage }
        defer { free(directory) }
        let path = String(cString: directory) + "/" + file.lastPathComponent
        var connection: OpaquePointer?
        let flags = SQLITE_OPEN_READWRITE | SQLITE_OPEN_CREATE | SQLITE_OPEN_NOFOLLOW
        let status = sqlite3_open_v2(path, &connection, flags, nil)
        defer { sqlite3_close(connection) }
        guard status == SQLITE_OK, let db = connection else { throw Failure.storage }
        try FileManager.default.setAttributes([.posixPermissions: 0o600], ofItemAtPath: path)
        sqlite3_busy_timeout(db, 150)
        try execute(db, "PRAGMA trusted_schema=OFF; PRAGMA secure_delete=ON; BEGIN IMMEDIATE")
        do {
            try execute(db, """
                CREATE TABLE IF NOT EXISTS memory (
                    id INTEGER PRIMARY KEY AUTOINCREMENT,
                    kind INTEGER NOT NULL CHECK(kind IN (1,2)),
                    payload BLOB NOT NULL
                )
                """)
            let result = try body(db)
            try execute(db, "COMMIT")
            return result
        } catch {
            try? execute(db, "ROLLBACK")
            throw error
        }
    }

    // Only an empty store may create a key. Losing Keychain access must never
    // result in overwriting older ciphertext with data under a replacement key.
    private func key(_ db: OpaquePointer, writing: Bool) throws -> SymmetricKey? {
        try statement(db, "SELECT id,payload,kind FROM memory LIMIT 1") { cursor in
            switch sqlite3_step(cursor) {
            case SQLITE_DONE: return writing ? try getKey(true) : nil
            case SQLITE_ROW:
                let secret = try getKey(false)
                if writing {
                    guard let kind = Kind(rawValue: Int(sqlite3_column_int(cursor, 2))) else { throw Failure.invalid }
                    // Verify the store even if writing the first row of another kind.
                    _ = try openRow(cursor, secret, kind)
                }
                return secret
            default: throw Failure.storage
            }
        }
    }

    private func context(_ kind: Kind, _ id: Int64) -> Data {
        Data("scubadive.memory.v1/\(kind.rawValue)/\(id)".utf8)
    }

    private func insert<T: Encodable>(_ db: OpaquePointer, _ key: SymmetricKey, _ kind: Kind,
                                      _ value: (Int64) -> T) throws {
        // Reserve an ID inside the transaction, then bind it to the sealed bytes.
        try execute(db, "INSERT INTO memory(kind,payload) VALUES(\(kind.rawValue),zeroblob(0))")
        let id = sqlite3_last_insert_rowid(db)
        let bytes = try JSONEncoder().encode(value(id))
        guard let data = try AES.GCM.seal(bytes, using: key, authenticating: context(kind, id)).combined,
              data.count <= 16_384 else { throw Failure.invalid }
        try statement(db, "UPDATE memory SET payload=? WHERE id=?") { cursor in
            try data.withUnsafeBytes { (buffer: UnsafeRawBufferPointer) in
                defer { sqlite3_clear_bindings(cursor) }
                guard sqlite3_bind_blob(cursor, 1, buffer.baseAddress, Int32(buffer.count), nil) == SQLITE_OK,
                      sqlite3_bind_int64(cursor, 2, id) == SQLITE_OK, sqlite3_step(cursor) == SQLITE_DONE,
                      sqlite3_changes(db) == 1 else { throw Failure.storage }
            }
        }
    }

    private func openRow(_ cursor: OpaquePointer, _ key: SymmetricKey, _ kind: Kind) throws -> Data {
        let id = sqlite3_column_int64(cursor, 0)
        let count = Int(sqlite3_column_bytes(cursor, 1))
        guard (28...16_384).contains(count), let blob = sqlite3_column_blob(cursor, 1) else { throw Failure.invalid }
        let sealed = try AES.GCM.SealedBox(combined: Data(bytes: blob, count: count))
        return try AES.GCM.open(sealed, using: key, authenticating: context(kind, id))
    }

    private func load<T: Decodable>(_ db: OpaquePointer, _ key: SymmetricKey, _ kind: Kind,
                                    as type: T.Type) throws -> [T] {
        try statement(db, "SELECT id,payload FROM memory WHERE kind=\(kind.rawValue) ORDER BY id") { cursor in
            var values = [T]()
            while true {
                let status = sqlite3_step(cursor)
                if status == SQLITE_DONE { return values }
                guard status == SQLITE_ROW else { throw Failure.storage }
                let bytes = try openRow(cursor, key, kind)
                values.append(try JSONDecoder().decode(type, from: bytes))
            }
        }
    }

    func notes() throws -> [String] {
        guard FileManager.default.fileExists(atPath: file.path) else { return [] }
        return try transaction { db in
            guard let key = try key(db, writing: false) else { return [] }
            return try load(db, key, .note, as: String.self)
        }
    }

    func saveNotes(_ notes: [String]) throws {
        if notes.isEmpty && !FileManager.default.fileExists(atPath: file.path) { return }
        try transaction { db in
            guard let key = try key(db, writing: !notes.isEmpty) else { return }
            // Verify existing notes before replacing them.
            _ = try load(db, key, .note, as: String.self)
            try execute(db, "DELETE FROM memory WHERE kind=\(Kind.note.rawValue)")
            for note in notes {
                try insert(db, key, .note) { _ in note }
            }
        }
    }

    private func remove(_ db: OpaquePointer, _ id: Int64) throws {
        try statement(db, "DELETE FROM memory WHERE kind=\(Kind.observation.rawValue) AND id=?") { cursor in
            guard sqlite3_bind_int64(cursor, 1, id) == SQLITE_OK, sqlite3_step(cursor) == SQLITE_DONE else {
                throw Failure.storage
            }
        }
    }

    private func recent(_ db: OpaquePointer, _ key: SymmetricKey) throws -> [Observation] {
        let rows = try load(db, key, .observation, as: Observation.self).sorted {
            $0.date == $1.date ? $0.id > $1.id : $0.date > $1.date
        }
        let cutoff = now().addingTimeInterval(-30 * 86_400)
        func normalize(_ value: String) -> String {
            value.lowercased().split(whereSeparator: \.isWhitespace).joined(separator: " ")
        }
        var seen = Set<[String]>()
        var kept = [Observation]()
        for row in rows {
            if row.date > cutoff, kept.count < 100, seen.insert([normalize(row.app), normalize(row.text)]).inserted {
                kept.append(row)
            } else {
                try remove(db, row.id)
            }
        }
        return kept
    }

    @discardableResult
    func observe(app: String, text: String) throws -> [Observation] {
        guard !text.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty,
              text.utf8.count <= 1024, app.utf8.count <= 256 else { throw Failure.invalid }
        return try transaction { db in
            guard let key = try key(db, writing: true) else { throw Failure.keyUnavailable }
            try insert(db, key, .observation) { Observation(id: $0, app: app, text: text, date: now()) }
            return try recent(db, key)
        }
    }

    func observations() throws -> [Observation] {
        guard FileManager.default.fileExists(atPath: file.path) else { return [] }
        return try transaction { db in
            guard let key = try key(db, writing: false) else { return [] }
            return try recent(db, key)
        }
    }

    func forget(_ id: Int64) throws {
        guard FileManager.default.fileExists(atPath: file.path) else { return }
        try transaction { try remove($0, id) }
    }

    func clearObservations() throws {
        guard FileManager.default.fileExists(atPath: file.path) else { return }
        try transaction { try execute($0, "DELETE FROM memory WHERE kind=\(Kind.observation.rawValue)") }
    }
}
