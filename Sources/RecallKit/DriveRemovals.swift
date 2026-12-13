import CryptoKit
import Foundation
import RecallDrive
import RecallStorage

public enum DriveRemovals {
    public enum Failure: Error, Equatable {
        case ambiguousCopy
        case invalidQueue
        case pendingRemovals
    }

    package static func enqueue(_ files: [String], directory: URL) throws -> Bool {
        guard !files.isEmpty, let settings = try DriveSettings.load(in: directory) else {
            return false
        }
        guard settings.account.wholeMatch(of: /[0-9a-f]{64}/) != nil else {
            throw Failure.invalidQueue
        }
        let hashes = Set(files.filter(isRecording).map { hash($0, account: settings.account) })
        guard !hashes.isEmpty else { return false }
        let queue = try queueDirectory(directory, create: true)
        let batch = queue.appendingPathComponent("\(settings.account)-\(UUID().uuidString).json")
        try JSONEncoder().encode(hashes).write(to: batch, options: .atomic)
        let handle = try FileHandle(forWritingTo: batch)
        defer { try? handle.close() }
        try handle.synchronize()
        return true
    }

    public static func finishDisconnect(
        database: RecallDatabase,
        directory: URL,
        accountID: String
    ) throws {
        try database.inTransaction {
            guard let settings = try DriveSettings.load(in: directory), settings.matches(accountID)
            else { throw DriveError.signedOut }
            guard try pending(in: directory, settings: settings).isEmpty else {
                throw Failure.pendingRemovals
            }
            try DriveSettings.remove(in: directory)
        }
    }

    private static func pending(in directory: URL, settings: DriveSettings) throws -> [URL] {
        let queue = try queueDirectory(directory, create: false)
        guard FileManager.default.fileExists(atPath: queue.path) else { return [] }
        return try FileManager.default.contentsOfDirectory(
            at: queue,
            includingPropertiesForKeys: nil
        ).filter {
            let name = $0.deletingPathExtension().lastPathComponent
            let prefix = settings.account + "-"
            return $0.pathExtension == "json" && name.hasPrefix(prefix)
                && UUID(uuidString: String(name.dropFirst(prefix.count))) != nil
        }
    }

    @discardableResult
    public static func flush(
        drive: DriveClient,
        directory: URL,
        accountID: String,
        database: RecallDatabase
    ) async throws -> Int {
        guard let settings = try DriveSettings.load(in: directory) else { return 0 }
        guard settings.matches(accountID) else { throw DriveError.signedOut }
        let batches = try pending(in: directory, settings: settings)
        guard !batches.isEmpty else { return 0 }
        try Task.checkCancellation()
        guard try await drive.accountID() == accountID else { throw DriveError.signedOut }
        let retained = try database.retainedMediaPaths()
        let copies = try await drive.list()
        let byHash = Dictionary(grouping: copies.filter { isRecording($0.name) }) {
            hash($0.name, account: settings.account)
        }
        let byID = Dictionary(grouping: copies, by: \.id)
        var removed = Set<String>()
        for batch in batches {
            try Task.checkCancellation()
            try MediaArchiver.requireRegular(batch)
            let hashes = try JSONDecoder().decode(Set<String>.self, from: Data(contentsOf: batch))
            for key in hashes {
                guard key.wholeMatch(of: /[0-9a-f]{64}/) != nil else { throw Failure.invalidQueue }
                guard let matches = byHash[key] else { continue }
                guard matches.count == 1, let copy = matches.first, byID[copy.id]?.count == 1
                else { throw Failure.ambiguousCopy }
                guard !retained.contains(copy.name) else { continue }
                try Task.checkCancellation()
                guard try DriveSettings.load(in: directory)?.matches(accountID) == true else {
                    throw DriveError.signedOut
                }
                if removed.insert(copy.id).inserted {
                    try await drive.delete(id: copy.id)
                }
            }
            try Task.checkCancellation()
            try FileManager.default.removeItem(at: batch)
        }
        return removed.count
    }

    private static func queueDirectory(_ directory: URL, create: Bool) throws -> URL {
        let url = directory.appendingPathComponent("drive-removals")
        let manager = FileManager.default
        if !manager.fileExists(atPath: url.path) {
            guard create else { return url }
            try manager.createDirectory(
                at: url,
                withIntermediateDirectories: false,
                attributes: [.posixPermissions: 0o700]
            )
        }
        let attributes = try manager.attributesOfItem(atPath: url.path)
        guard attributes[.type] as? FileAttributeType == .typeDirectory else {
            throw Failure.invalidQueue
        }
        return url
    }

    private static func isRecording(_ file: String) -> Bool {
        let parts = file.split(separator: "/", omittingEmptySubsequences: false)
        guard parts.count == 4, parts[0] == "media",
            parts[2].wholeMatch(of: /[0-9]{4}-[0-9]{2}-[0-9]{2}/) != nil
        else { return false }
        let name = parts[3].split(separator: ".", omittingEmptySubsequences: false)
        guard name.count == 3, UUID(uuidString: String(name[0])) != nil, name[2] == "enc"
        else { return false }
        switch parts[1] {
        case "video": return name[1] == "mp4" || name[1] == "mov"
        case "audio": return name[1] == "m4a"
        default: return false
        }
    }

    private static func hash(_ file: String, account: String) -> String {
        SHA256.hash(data: Data("\(account)/\(file)".utf8)).map { String(format: "%02x", $0) }
            .joined()
    }
}
