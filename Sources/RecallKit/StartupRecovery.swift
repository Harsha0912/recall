import Foundation
import RecallStorage

public struct StartupRecovery: Sendable {
    struct DatabaseChanged: Error, CustomStringConvertible {
        let description =
            "The database was moved or replaced while Recall was trying to open it again."
    }

    public static let interval: TimeInterval = 30

    let began: Date
    private let dataDirectory: URL
    private let database: DatabaseFileWatch?
    private var copies: Set<String>?
    private var failedAt: Date?

    public init(dataDirectory: URL) {
        began = Date()
        self.dataDirectory = dataDirectory
        database =
            Self.hasData(in: dataDirectory) ? DatabaseFileWatch(dataDirectory: dataDirectory) : nil
        copies = Self.copies(in: dataDirectory)
    }

    public mutating func willTry() {
        copies = Self.copies(in: dataDirectory)
    }

    public mutating func failed(_ error: any Error, at now: Date = Date()) {
        failedAt = Self.canClear(error) && (Self.neverBegan(error) || leftNoCopy) ? now : nil
    }

    public func isDue(now: Date = Date()) -> Bool {
        guard let failedAt, abs(now.timeIntervalSince(failedAt)) >= Self.interval,
            findsSameDatabase
        else { return false }
        return Self.copies(in: dataDirectory) != nil
    }

    private static func neverBegan(_ error: any Error) -> Bool {
        guard case StorageError.lockWaitTimedOut(let path, _) = error else { return false }
        return path.hasSuffix(ProcessLock.schema.fileName)
    }

    private var leftNoCopy: Bool {
        guard let copies, let found = Self.copies(in: dataDirectory) else { return false }
        return found.isSubset(of: copies)
    }

    public var findsSameDatabase: Bool {
        database?.isStillThere() == true && Self.hasData(in: dataDirectory)
    }

    static func canClear(_ error: any Error) -> Bool {
        if let storage = error as? StorageError { return storage.canClear }
        let failure = error as NSError
        return failure.domain == NSPOSIXErrorDomain && failure.code == Int(ENOSPC)
            || failure.domain == NSCocoaErrorDomain
                && failure.code == CocoaError.fileWriteOutOfSpace.rawValue
    }

    private static func hasData(in directory: URL) -> Bool {
        let file = directory.appendingPathComponent(RecallDatabase.fileName)
        let attributes = try? FileManager.default.attributesOfItem(atPath: file.path)
        return ((attributes?[.size] as? NSNumber)?.int64Value ?? 0) > 0
    }

    private static func copies(in directory: URL) -> Set<String>? {
        (try? DatabaseUpgrade.listBackups(in: directory)).map { Set($0.map(\.name)) }
    }
}
