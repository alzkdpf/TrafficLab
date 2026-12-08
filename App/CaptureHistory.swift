import Foundation
import SQLite3

/// Owns one temporary database for a capture session. Calls are serialized so
/// body searches and writes can run away from the UI.
final class CaptureHistory: @unchecked Sendable {
    private let queue = DispatchQueue(label: "TrafficLab.capture-history")
    private let directory: URL
    private let db: OpaquePointer
    private let lease: Int32
    private let encoder = JSONEncoder()
    private let decoder = JSONDecoder()

    private struct ResponsePreview: Decodable {
        let responseBody: String
    }

    init(root: URL) throws {
        let files = FileManager.default
        try files.createDirectory(at: root, withIntermediateDirectories: true, attributes: [.posixPermissions: 0o700])
        let gate = open(root.appendingPathComponent(".lock").path, O_CREAT | O_RDWR | O_NOFOLLOW, 0o600)
        guard gate >= 0 else { throw CocoaError(.fileWriteUnknown) }
        defer { close(gate) }
        guard flock(gate, LOCK_EX) == 0 else { throw CocoaError(.fileWriteUnknown) }
        for old in (try? files.contentsOfDirectory(at: root, includingPropertiesForKeys: [.isDirectoryKey, .isSymbolicLinkKey])) ?? [] {
            guard UUID(uuidString: old.lastPathComponent) != nil,
                  let values = try? old.resourceValues(forKeys: [.isDirectoryKey, .isSymbolicLinkKey]),
                  values.isDirectory == true, values.isSymbolicLink == false else { continue }
            let prior = open(old.appendingPathComponent(".lock").path, O_CREAT | O_RDWR | O_NOFOLLOW, 0o600)
            guard prior >= 0 else { continue }
            if flock(prior, LOCK_EX | LOCK_NB) == 0 { try? files.removeItem(at: old) }
            close(prior)
        }
        let directory = root.appendingPathComponent(UUID().uuidString, isDirectory: true)
        try files.createDirectory(at: directory, withIntermediateDirectories: false, attributes: [.posixPermissions: 0o700])
        let lease = open(directory.appendingPathComponent(".lock").path, O_CREAT | O_RDWR | O_NOFOLLOW, 0o600)
        guard lease >= 0, flock(lease, LOCK_EX | LOCK_NB) == 0 else {
            if lease >= 0 { close(lease) }
            try? files.removeItem(at: directory)
            throw CocoaError(.fileWriteUnknown)
        }
        var handle: OpaquePointer?
        guard sqlite3_open(directory.appendingPathComponent("capture.sqlite").path, &handle) == SQLITE_OK,
              let handle else {
            sqlite3_close(handle)
            close(lease)
            try? files.removeItem(at: directory)
            throw CocoaError(.fileWriteUnknown)
        }
        self.directory = directory
        db = handle
        self.lease = lease
        do {
            try execute("PRAGMA cache_size=-4096; PRAGMA max_page_count=131072; PRAGMA secure_delete=ON; CREATE TABLE detail(id TEXT PRIMARY KEY, payload BLOB NOT NULL) WITHOUT ROWID;")
        } catch {
            // Swift calls deinit after a failed fully initialized throwing init.
            throw error
        }
    }

    deinit {
        sqlite3_close(db)
        try? FileManager.default.removeItem(at: directory)
        close(lease)
    }

    func apply(_ flows: [CapturedFlow], removing ids: [String]) throws {
        try queue.sync {
            try execute("BEGIN")
            do {
                try withStatement("DELETE FROM detail WHERE id = ?") { statement in
                    for id in ids {
                        bind(id, to: statement)
                        guard sqlite3_step(statement) == SQLITE_DONE else { throw databaseError() }
                        sqlite3_reset(statement)
                    }
                }
                try withStatement("INSERT OR REPLACE INTO detail VALUES (?, ?)") { statement in
                    for flow in flows {
                        let bytes = try encoder.encode(flow)
                        bind(flow.id, to: statement)
                        let result = bytes.withUnsafeBytes {
                            sqlite3_bind_blob(statement, 2, $0.baseAddress, Int32($0.count), Self.transient)
                        }
                        guard result == SQLITE_OK, sqlite3_step(statement) == SQLITE_DONE else { throw databaseError() }
                        sqlite3_reset(statement)
                    }
                }
                try execute("COMMIT")
            } catch {
                try? execute("ROLLBACK")
                throw error
            }
        }
    }

    func clear() throws {
        try queue.sync { try execute("DELETE FROM detail") }
    }

    func flow(_ id: String) -> CapturedFlow? {
        queue.sync { try? withStatement("SELECT payload FROM detail WHERE id = ?") { read(id, from: $0) } }
    }

    func matchingBodies(_ ids: [String], query: String) -> Set<String> {
        (try? withStatementOnQueue("SELECT payload FROM detail WHERE id = ?") { statement in
            Set(ids.filter {
                guard let preview: ResponsePreview = read($0, from: statement) else { return false }
                return preview.responseBody.localizedCaseInsensitiveContains(query)
            })
        }) ?? []
    }

    private func read<T: Decodable>(_ id: String, from statement: OpaquePointer) -> T? {
        sqlite3_reset(statement)
        bind(id, to: statement)
        guard sqlite3_step(statement) == SQLITE_ROW, let blob = sqlite3_column_blob(statement, 0) else { return nil }
        return try? decoder.decode(T.self, from: Data(bytes: blob, count: Int(sqlite3_column_bytes(statement, 0))))
    }

    private func withStatementOnQueue<T>(_ sql: String, _ use: (OpaquePointer) throws -> T) throws -> T {
        try queue.sync { try withStatement(sql, use) }
    }

    private func withStatement<T>(_ sql: String, _ use: (OpaquePointer) throws -> T) throws -> T {
        var statement: OpaquePointer?
        guard sqlite3_prepare_v2(db, sql, -1, &statement, nil) == SQLITE_OK, let statement else { throw databaseError() }
        defer { sqlite3_finalize(statement) }
        return try use(statement)
    }

    private func bind(_ id: String, to statement: OpaquePointer) {
        sqlite3_bind_text(statement, 1, id, -1, Self.transient)
    }

    private static let transient = unsafeBitCast(-1, to: sqlite3_destructor_type.self)

    private func execute(_ sql: String) throws {
        guard sqlite3_exec(db, sql, nil, nil, nil) == SQLITE_OK else { throw databaseError() }
    }

    static func isFull(_ error: Error) -> Bool {
        let error = error as NSError
        return error.domain == "TrafficLab.CaptureHistory" && error.code == Int(SQLITE_FULL)
    }

    private func databaseError() -> NSError {
        NSError(domain: "TrafficLab.CaptureHistory", code: Int(sqlite3_errcode(db)),
                userInfo: [NSLocalizedDescriptionKey: String(cString: sqlite3_errmsg(db))])
    }
}
