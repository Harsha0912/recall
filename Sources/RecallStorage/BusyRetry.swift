import Foundation
import SQLCipher

public struct BusyRetry: Sendable {
    public static let standard = BusyRetry(attempts: 6)

    public var attempts: Int
    public var beforeRetry: @Sendable () -> Void

    public init(attempts: Int, beforeRetry: @escaping @Sendable () -> Void = {}) {
        self.attempts = attempts
        self.beforeRetry = beforeRetry
    }

    public func run<Value>(_ body: () throws -> Value) throws -> Value {
        var attempt = 1
        while true {
            do {
                return try body()
            } catch let error where Self.isBusy(error) && attempt < attempts {
                attempt += 1
                beforeRetry()
            }
        }
    }

    public static func isBusy(_ error: any Error) -> Bool {
        guard case .sqlite(let code, _) = error as? StorageError else { return false }
        let primary = code & 0xff
        return primary == SQLITE_BUSY || primary == SQLITE_LOCKED
    }
}
