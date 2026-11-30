import Foundation
import SQLCipher

/// A small wrapper around one SQLCipher connection.
///
/// It only knows how to open, unlock, run SQL and step through rows.
/// `MomentStore` builds on it and is the only code that writes SQL for moments.
/// We keep our own wrapper instead of a big library so every line that touches
/// the database is something you can read in this folder.
final class Database {
    /// How long a write waits for another connection to finish its write.
    ///
    /// The menu bar app and `recall capture` can write to the same file at
    /// the same moment. Without a wait, SQLite fails the second write at once
    /// with "database is locked". A write takes a few milliseconds, so five
    /// seconds is plenty and still gives up on a connection that hangs.
    static let busyTimeoutMilliseconds: Int32 = 5_000

    private let handle: OpaquePointer

    /// Several recorders share one connection from different threads. SQLite
    /// is thread safe on its own, but "run this statement, then read how many
    /// rows it changed" must not be split by another thread's statement. Every
    /// store method runs inside `locked`, so its steps stay together.
    /// It is recursive so a transaction can call store methods.
    private let lock = NSRecursiveLock()

    /// Opens (or creates) the file at `url` and unlocks it with `key`.
    ///
    /// Throws `StorageError.wrongKey` when the file exists but `key` does not
    /// decrypt it.
    init(url: URL, key: Data) throws {
        var connection: OpaquePointer?
        let flags = SQLITE_OPEN_READWRITE | SQLITE_OPEN_CREATE | SQLITE_OPEN_FULLMUTEX
        let status = sqlite3_open_v2(url.path, &connection, flags, nil)
        guard status == SQLITE_OK, let connection else {
            let message = connection.map { String(cString: sqlite3_errmsg($0)) } ?? "unknown"
            sqlite3_close(connection)
            throw StorageError.sqlite(code: status, message: message)
        }
        handle = connection
        sqlite3_busy_timeout(handle, Self.busyTimeoutMilliseconds)

        do {
            try requireSQLCipher()
            try unlock(with: key)
            // SQLite ignores REFERENCES ... ON DELETE unless this is on, and
            // it is off by default on every new connection.
            try execute("PRAGMA foreign_keys = ON")
            // Zero the bytes of deleted rows and freed pages, so a delete
            // leaves no copy behind inside the file. FAST would leave old
            // content on free pages. See DECISIONS.md.
            try execute("PRAGMA secure_delete = ON")
        } catch {
            sqlite3_close(handle)
            throw error
        }
    }

    deinit {
        sqlite3_close(handle)
    }

    /// Runs one or more SQL statements that return no rows.
    func execute(_ sql: String) throws {
        var errorMessage: UnsafeMutablePointer<CChar>?
        let status = sqlite3_exec(handle, sql, nil, nil, &errorMessage)
        if status != SQLITE_OK {
            let message = errorMessage.map { String(cString: $0) } ?? "unknown"
            sqlite3_free(errorMessage)
            throw StorageError.sqlite(code: status, message: message)
        }
    }

    /// Compiles one SQL statement so you can bind values and read rows.
    func prepare(_ sql: String) throws -> Statement {
        var statement: OpaquePointer?
        let status = sqlite3_prepare_v2(handle, sql, -1, &statement, nil)
        guard status == SQLITE_OK, let statement else {
            throw StorageError.sqlite(code: status, message: lastErrorMessage)
        }
        return Statement(handle: statement, database: self)
    }

    /// How many rows the last INSERT, UPDATE or DELETE touched.
    var changes: Int {
        Int(sqlite3_changes(handle))
    }

    /// The `rowid` of the last row this connection inserted.
    var lastInsertRowID: Int64 {
        sqlite3_last_insert_rowid(handle)
    }

    var lastErrorMessage: String {
        String(cString: sqlite3_errmsg(handle))
    }

    /// Runs `body` while no other thread can use this connection.
    func locked<Result>(_ body: () throws -> Result) rethrows -> Result {
        lock.lock()
        defer { lock.unlock() }
        return try body()
    }

    /// Runs `body` inside a transaction. If it throws, nothing it did is kept.
    func inTransaction<Result>(_ body: () throws -> Result) throws -> Result {
        try locked {
            try execute("BEGIN IMMEDIATE")
            do {
                let result = try body()
                try execute("COMMIT")
                return result
            } catch {
                try? execute("ROLLBACK")
                throw error
            }
        }
    }

    /// Stops with an error if we are linked against plain SQLite by mistake.
    ///
    /// Plain SQLite ignores `PRAGMA key` without complaint, which would leave
    /// the database unencrypted. `cipher_version` only answers in SQLCipher.
    private func requireSQLCipher() throws {
        let statement = try prepare("PRAGMA cipher_version")
        guard try statement.step(), statement.string(at: 0) != nil else {
            throw StorageError.notSQLCipher
        }
    }

    /// Hands SQLCipher the raw 256-bit key, then reads the schema to check it.
    ///
    /// The `x'...'` form means "use these bytes as the key". SQLCipher then
    /// skips its slow password-stretching step, which we do not need because
    /// the key is already random.
    private func unlock(with key: Data) throws {
        guard key.count == DatabaseKey.byteCount else {
            throw StorageError.badKeyLength(key.count)
        }
        let hex = key.map { String(format: "%02x", $0) }.joined()
        try execute("PRAGMA key = \"x'\(hex)'\"")

        // SQLCipher only tries the key when it first reads a page.
        // A wrong key shows up here as "file is not a database".
        do {
            try execute("SELECT count(*) FROM sqlite_master")
        } catch StorageError.sqlite(let code, _) where code == SQLITE_NOTADB {
            throw StorageError.wrongKey
        }
    }
}
