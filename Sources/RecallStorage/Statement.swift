import Foundation
import SQLCipher

/// One compiled SQL statement. Bind values by position, then call `step()`
/// until it returns false.
///
/// Positions start at 1 for binding (SQLite's rule) and at 0 for reading
/// columns (also SQLite's rule).
final class Statement {
    private let handle: OpaquePointer
    // Kept so the connection outlives every statement made from it.
    private let database: Database

    /// Tells SQLite to copy bound text right away, so our Swift string can go
    /// away safely. In C this is the `SQLITE_TRANSIENT` macro.
    private static let copyText = unsafeBitCast(-1, to: sqlite3_destructor_type.self)

    init(handle: OpaquePointer, database: Database) {
        self.handle = handle
        self.database = database
    }

    deinit {
        sqlite3_finalize(handle)
    }

    func bind(_ value: String?, at position: Int32) throws {
        let status: Int32
        if let value {
            // An explicit byte count, because -1 makes SQLite stop at the first NUL character.
            let byteCount = Int32(value.utf8.count)
            status = sqlite3_bind_text(handle, position, value, byteCount, Self.copyText)
        } else {
            status = sqlite3_bind_null(handle, position)
        }
        try check(status)
    }

    func bind(_ value: Double?, at position: Int32) throws {
        let status: Int32
        if let value {
            status = sqlite3_bind_double(handle, position, value)
        } else {
            status = sqlite3_bind_null(handle, position)
        }
        try check(status)
    }

    func bind(_ value: Int, at position: Int32) throws {
        try check(sqlite3_bind_int64(handle, position, Int64(value)))
    }

    func bind(_ value: Int?, at position: Int32) throws {
        if let value {
            try bind(value, at: position)
        } else {
            try check(sqlite3_bind_null(handle, position))
        }
    }

    func bind(_ value: Int64?, at position: Int32) throws {
        if let value {
            try check(sqlite3_bind_int64(handle, position, value))
        } else {
            try check(sqlite3_bind_null(handle, position))
        }
    }

    /// Binds raw bytes, such as a vector.
    func bind(_ value: Data, at position: Int32) throws {
        let status = value.withUnsafeBytes { bytes in
            sqlite3_bind_blob(
                handle,
                position,
                bytes.baseAddress,
                Int32(bytes.count),
                Self.copyText
            )
        }
        try check(status)
    }

    /// Binds a `Date` as seconds since 1970, the way every time column is stored.
    func bind(_ value: Date?, at position: Int32) throws {
        try bind(value?.timeIntervalSince1970, at: position)
    }

    /// Moves to the next row. Returns false when there are no more rows.
    func step() throws -> Bool {
        let status = sqlite3_step(handle)
        switch status {
        case SQLITE_ROW: return true
        case SQLITE_DONE: return false
        default: throw StorageError.sqlite(code: status, message: database.lastErrorMessage)
        }
    }

    func string(at column: Int32) -> String? {
        guard let text = sqlite3_column_text(handle, column) else { return nil }
        // Read by byte count, not up to the first NUL, so text with a NUL comes back whole.
        let byteCount = Int(sqlite3_column_bytes(handle, column))
        return String(decoding: UnsafeBufferPointer(start: text, count: byteCount), as: UTF8.self)
    }

    /// The bytes of a BLOB column. Empty for NULL or a zero-length value.
    func data(at column: Int32) -> Data {
        let count = Int(sqlite3_column_bytes(handle, column))
        guard count > 0, let bytes = sqlite3_column_blob(handle, column) else { return Data() }
        return Data(bytes: bytes, count: count)
    }

    func double(at column: Int32) -> Double {
        sqlite3_column_double(handle, column)
    }

    func isNull(at column: Int32) -> Bool {
        sqlite3_column_type(handle, column) == SQLITE_NULL
    }

    func int(at column: Int32) -> Int {
        Int(sqlite3_column_int64(handle, column))
    }

    func optionalInt(at column: Int32) -> Int? {
        isNull(at: column) ? nil : int(at: column)
    }

    func int64(at column: Int32) -> Int64 {
        sqlite3_column_int64(handle, column)
    }

    func optionalInt64(at column: Int32) -> Int64? {
        isNull(at: column) ? nil : int64(at: column)
    }

    func date(at column: Int32) -> Date {
        Date(timeIntervalSince1970: double(at: column))
    }

    func optionalString(at column: Int32) -> String? {
        isNull(at: column) ? nil : string(at: column)
    }

    private func check(_ status: Int32) throws {
        if status != SQLITE_OK {
            throw StorageError.sqlite(code: status, message: database.lastErrorMessage)
        }
    }
}
