import Foundation
import SQLCipher

final class Database {
    static let busyTimeoutMilliseconds: Int32 = 5_000

    static let sqlCipherStartStatus: Int32 = sqlite3_initialize()

    private let handle: OpaquePointer

    private let lock = NSRecursiveLock()

    private var afterCommit: [() -> Void] = []

    init(
        url: URL,
        key: Data,
        exclusive: Bool = false,
        busyMilliseconds: Int32 = busyTimeoutMilliseconds
    ) throws {
        guard key.count == DatabaseKey.byteCount else {
            throw StorageError.badKeyLength(key.count)
        }
        let started = Self.sqlCipherStartStatus
        guard started == SQLITE_OK else {
            throw StorageError.sqlite(code: started, message: "SQLCipher did not start")
        }
        var connection: OpaquePointer?
        let flags = SQLITE_OPEN_READWRITE | SQLITE_OPEN_CREATE | SQLITE_OPEN_FULLMUTEX
        let status = sqlite3_open_v2(url.path, &connection, flags, nil)
        guard status == SQLITE_OK, let connection else {
            let message = connection.map { String(cString: sqlite3_errmsg($0)) } ?? "unknown"
            sqlite3_close(connection)
            throw StorageError.sqlite(code: status, message: message)
        }
        handle = connection
        sqlite3_busy_timeout(handle, busyMilliseconds)

        try requireSQLCipher()
        try unlock(with: key, exclusive: exclusive)
        let registered = HiddenFunction.register(on: handle)
        guard registered == SQLITE_OK else {
            throw StorageError.sqlite(code: registered, message: lastErrorMessage)
        }
        try execute("PRAGMA foreign_keys = ON")
        try execute("PRAGMA secure_delete = ON")
    }

    deinit {
        sqlite3_close(handle)
    }

    func setBusyTimeout(milliseconds: Int32) {
        sqlite3_busy_timeout(handle, milliseconds)
    }

    func execute(_ sql: String) throws {
        var errorMessage: UnsafeMutablePointer<CChar>?
        let status = sqlite3_exec(handle, sql, nil, nil, &errorMessage)
        if status != SQLITE_OK {
            let message = errorMessage.map { String(cString: $0) } ?? "unknown"
            sqlite3_free(errorMessage)
            throw StorageError.sqlite(code: status, message: message)
        }
    }

    func prepare(_ sql: String) throws -> Statement {
        var statement: OpaquePointer?
        let status = sqlite3_prepare_v2(handle, sql, -1, &statement, nil)
        guard status == SQLITE_OK, let statement else {
            throw StorageError.sqlite(code: status, message: lastErrorMessage)
        }
        return Statement(handle: statement, database: self)
    }

    var changes: Int {
        Int(sqlite3_changes(handle))
    }

    var lastInsertRowID: Int64 {
        sqlite3_last_insert_rowid(handle)
    }

    func isAtPath(_ path: String) -> Bool {
        locked {
            var moved: Int32 = 1
            guard sqlite3_file_control(handle, "main", SQLITE_FCNTL_HAS_MOVED, &moved) == SQLITE_OK,
                moved == 0, let opened = sqlite3_db_filename(handle, "main")
            else { return false }
            if strcmp(opened, path) == 0 { return true }
            var original = stat()
            var current = stat()
            return stat(opened, &original) == 0 && stat(path, &current) == 0
                && original.st_dev == current.st_dev && original.st_ino == current.st_ino
        }
    }

    var lastErrorMessage: String {
        String(cString: sqlite3_errmsg(handle))
    }

    func locked<Result>(_ body: () throws -> Result) rethrows -> Result {
        lock.lock()
        defer { lock.unlock() }
        return try body()
    }

    func inTransaction<Result>(_ body: () throws -> Result) throws -> Result {
        try locked {
            try execute("BEGIN IMMEDIATE")
            afterCommit = []
            do {
                let result = try body()
                try execute("COMMIT")
                let committed = afterCommit
                afterCommit = []
                for action in committed { action() }
                return result
            } catch {
                afterCommit = []
                try? execute("ROLLBACK")
                throw error
            }
        }
    }

    func inWriteScope<Result>(_ body: () throws -> Result) throws -> Result {
        try locked {
            guard sqlite3_get_autocommit(handle) == 0 else {
                return try inTransaction(body)
            }
            try execute("SAVEPOINT recall_write")
            let queued = afterCommit.count
            do {
                let result = try body()
                try execute("RELEASE recall_write")
                return result
            } catch {
                afterCommit.removeSubrange(min(queued, afterCommit.count)...)
                try? execute("ROLLBACK TO recall_write")
                try? execute("RELEASE recall_write")
                throw error
            }
        }
    }

    func whenCommitted(_ action: @escaping () -> Void) {
        locked {
            guard sqlite3_get_autocommit(handle) == 0 else { return action() }
            afterCommit.append(action)
        }
    }

    private func requireSQLCipher() throws {
        let statement = try prepare("PRAGMA cipher_version")
        guard try statement.step(), statement.string(at: 0) != nil else {
            throw StorageError.notSQLCipher
        }
    }

    private func unlock(with key: Data, exclusive: Bool) throws {
        let hex = key.map { String(format: "%02x", $0) }.joined()
        do {
            try execute("PRAGMA key = \"x'\(hex)'\"")
        } catch StorageError.sqlite(let code, let message) {
            throw StorageError.keyNotAccepted(code: code, message: message)
        }
        if exclusive {
            try execute("PRAGMA locking_mode = EXCLUSIVE")
        }

        do {
            try execute("SELECT count(*) FROM sqlite_master")
        } catch StorageError.sqlite(let code, _) where code == SQLITE_NOTADB {
            throw StorageError.wrongKey
        }
    }
}
