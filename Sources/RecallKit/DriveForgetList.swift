import CryptoKit
import Foundation
import RecallStorage

public enum DriveForgetList {
    static let fileName = "google-drive-forget"
    static let recoveryFileName = "google-drive-forget-recovery"

    package struct Snapshot: Sendable {
        fileprivate let names: Set<String>
        fileprivate let recovered: Set<Data>
        fileprivate let database: RecallDatabase?
        fileprivate let committed: [String: String]

        var isEmpty: Bool { names.isEmpty && recovered.isEmpty && committed.isEmpty }

        func contains(_ name: String) -> Bool {
            committed[name] != nil || names.contains(name)
                || (!recovered.isEmpty && recovered.contains(digest(name)))
        }
    }

    private struct SavedForRetry: Error, CustomStringConvertible {
        let description =
            "Could not update the removal list. Recall saved this request for retry. "
            + "The list must be readable and writable before cleanup can finish."
    }

    public static func add(_ files: [String], in dataDirectory: URL) throws {
        guard !files.isEmpty else { return }
        try ProcessLock.driveForget.held(in: dataDirectory) {
            try updateLocked(in: dataDirectory) { $0.formUnion(files) }
        }
    }

    static func addIfEnabled(_ files: [String], in directory: URL) throws -> Bool {
        guard GoogleDriveSwitch.isOn(in: directory) else { return false }
        return try ProcessLock.driveForget.held(in: directory) {
            guard GoogleDriveSwitch.isOn(in: directory) else { return false }
            guard !files.isEmpty else { return try !snapshotLocked(in: directory).isEmpty }
            do {
                try updateLocked(in: directory) { $0.formUnion(files) }
            } catch {
                var pending = try recovery(in: directory)
                pending.formUnion(files.map(digest))
                try writeRecovery(pending, in: directory)
                throw SavedForRetry()
            }
            return true
        }
    }

    package static func turnOffIfEmpty(in directory: URL, database: RecallDatabase? = nil) throws
        -> Bool
    {
        let transfer = try DriveTransfer.begin(in: directory)
        defer { try? transfer.close() }
        return try ProcessLock.driveForget.held(in: directory) {
            guard try snapshotLocked(in: directory, database: database).isEmpty else {
                return false
            }
            try GoogleDriveSwitch.set(false, in: directory)
            return true
        }
    }

    public static func pending(in dataDirectory: URL) -> Set<String> {
        (try? loadPending(in: dataDirectory)) ?? []
    }

    package static func snapshot(in directory: URL, database: RecallDatabase? = nil) throws
        -> Snapshot
    {
        try ProcessLock.driveForget.held(in: directory) {
            try snapshotLocked(in: directory, database: database)
        }
    }

    private static func snapshotLocked(in directory: URL, database: RecallDatabase? = nil) throws
        -> Snapshot
    {
        try Snapshot(
            names: loadPending(in: directory),
            recovered: recovery(in: directory),
            database: database,
            committed: database?.pendingDriveRemovals() ?? [:]
        )
    }

    package static func acknowledge(
        _ snapshot: Snapshot,
        keeping failed: Set<String> = [],
        in directory: URL
    ) throws {
        guard !snapshot.isEmpty else { return }
        try ProcessLock.driveForget.held(in: directory) {
            let current = try recovery(in: directory)
            try updateLocked(in: directory) { $0.subtract(snapshot.names.subtracting(failed)) }
            let handled = snapshot.recovered.subtracting(failed.map(digest))
            let remaining = current.subtracting(handled)
            if remaining != current { try writeRecovery(remaining, in: directory) }
            try snapshot.database?.acknowledgeDriveRemovals(
                snapshot.committed.filter { !failed.contains($0.key) }
            )
        }
    }

    private static func digest(_ name: String) -> Data {
        Data(SHA256.hash(data: Data(name.utf8)))
    }

    private static func recovery(in directory: URL) throws -> Set<Data> {
        let url = directory.appendingPathComponent(recoveryFileName)
        do {
            let data = try Data(contentsOf: url)
            let saved = try PropertyListDecoder().decode(Set<Data>.self, from: data)
            guard !saved.isEmpty, saved.allSatisfy({ $0.count == SHA256.byteCount }) else {
                throw CocoaError(.fileReadCorruptFile)
            }
            return saved
        } catch CocoaError.fileReadNoSuchFile {
            return []
        }
    }

    private static func writeRecovery(_ saved: Set<Data>, in directory: URL) throws {
        let url = directory.appendingPathComponent(recoveryFileName)
        if saved.isEmpty {
            try FileManager.default.removeItem(at: url)
        } else {
            let encoder = PropertyListEncoder()
            encoder.outputFormat = .binary
            try encoder.encode(saved).write(to: url, options: .atomic)
        }
    }

    package static func loadPending(in dataDirectory: URL) throws -> Set<String> {
        let url = dataDirectory.appendingPathComponent(fileName)
        do {
            let text = try String(contentsOf: url, encoding: .utf8)
            guard text.isEmpty || text.hasSuffix("\n") else {
                throw CocoaError(.fileReadCorruptFile)
            }
            return Set(text.split(separator: "\n").map(String.init))
        } catch CocoaError.fileReadNoSuchFile {
            return []
        }
    }

    public static func remove(_ handled: Set<String>, in dataDirectory: URL) throws {
        guard !handled.isEmpty else { return }
        try ProcessLock.driveForget.held(in: dataDirectory) {
            try updateLocked(in: dataDirectory) { $0.subtract(handled) }
        }
    }

    private static func updateLocked(in directory: URL, _ change: (inout Set<String>) -> Void)
        throws
    {
        let current = try loadPending(in: directory)
        var next = current
        change(&next)
        guard current != next else { return }
        let url = directory.appendingPathComponent(fileName)
        if next.isEmpty {
            try FileManager.default.removeItem(at: url)
        } else {
            let lines = next.sorted().map { $0 + "\n" }.joined()
            try Data(lines.utf8).write(to: url, options: .atomic)
        }
    }
}
