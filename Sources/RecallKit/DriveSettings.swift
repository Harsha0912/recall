import CryptoKit
import Foundation

public struct DriveSettings: Codable, Equatable, Sendable {
    public let account: String
    public var freeSpace: Bool
    public var paused = false

    public init(accountID: String, freeSpace: Bool = false) {
        account = Self.fingerprint(accountID)
        self.freeSpace = freeSpace
    }

    public func matches(_ accountID: String) -> Bool {
        !accountID.isEmpty && account == Self.fingerprint(accountID)
    }

    private static func fingerprint(_ value: String) -> String {
        SHA256.hash(data: Data(value.utf8)).map { String(format: "%02x", $0) }.joined()
    }

    private static func url(_ folder: URL) -> URL {
        folder.appendingPathComponent("drive-sync.json")
    }

    public static func load(in folder: URL) throws -> Self? {
        let file = url(folder)
        do {
            return try JSONDecoder().decode(Self.self, from: Data(contentsOf: file))
        } catch let error as CocoaError where error.code == .fileReadNoSuchFile {
            return nil
        }
    }

    public func save(in folder: URL) throws {
        try JSONEncoder().encode(self).write(to: Self.url(folder), options: .atomic)
    }

    private static func holdFile(_ folder: URL) -> URL {
        folder.appendingPathComponent("drive-cleanup-hold")
    }

    static func protectsRecordings(in folder: URL) throws -> Bool {
        try load(in: folder) != nil || cleanupOnHold(in: folder)
    }

    public static func cleanupOnHold(in folder: URL) -> Bool {
        FileManager.default.fileExists(atPath: holdFile(folder).path)
    }

    public static func holdCleanup(in folder: URL) throws {
        try Data().write(to: holdFile(folder), options: .atomic)
    }

    public static func resumeCleanup(in folder: URL) throws {
        try FileManager.default.removeItem(at: holdFile(folder))
    }

    public static func remove(in folder: URL) throws {
        try FileManager.default.removeItem(at: url(folder))
    }
}

public enum DriveRetentionError: LocalizedError {
    case enabled

    public var errorDescription: String? {
        "Google Drive sync is on. Use the Google Drive menu to free space after verifying a copy."
    }
}
