import Foundation
import RecallStorage

public struct StartupRecovery: Sendable {
    struct DatabaseChanged: Error, CustomStringConvertible {
        let description =
            "The database was moved or replaced while Recall was trying to open it again."
    }

    public static let interval: TimeInterval = 30

    private let dataDirectory: URL
    private let database: DatabaseFileWatch?
    private let copies: Set<String>?
    private var failedAt: Date?

    public init(dataDirectory: URL) {
        self.dataDirectory = dataDirectory
        let file = dataDirectory.appendingPathComponent(RecallDatabase.fileName)
        let attributes = try? FileManager.default.attributesOfItem(atPath: file.path)
        let bytes = (attributes?[.size] as? NSNumber)?.int64Value ?? 0
        database = bytes > 0 ? DatabaseFileWatch(dataDirectory: dataDirectory) : nil
        copies = Self.copies(in: dataDirectory)
    }

    public mutating func failed(_ error: any Error, at now: Date = Date()) {
        failedAt = Self.canClear(error) ? now : nil
    }

    public func isDue(now: Date = Date()) -> Bool {
        guard let failedAt, abs(now.timeIntervalSince(failedAt)) >= Self.interval,
            findsSameDatabase, let copies, let found = Self.copies(in: dataDirectory)
        else { return false }
        return found.isSubset(of: copies)
    }

    public var findsSameDatabase: Bool { database?.isStillThere() == true }

    static func canClear(_ error: any Error) -> Bool {
        if let storage = error as? StorageError { return storage.canClear }
        let failure = error as NSError
        return failure.domain == NSPOSIXErrorDomain && failure.code == Int(ENOSPC)
            || failure.domain == NSCocoaErrorDomain
                && failure.code == CocoaError.fileWriteOutOfSpace.rawValue
    }

    private static func copies(in directory: URL) -> Set<String>? {
        (try? DatabaseUpgrade.listBackups(in: directory)).map { Set($0.map(\.name)) }
    }
}
