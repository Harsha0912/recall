import Foundation
import RecallStorage

public enum DriveForgetList {
    static let fileName = "google-drive-forget"

    public static func add(_ files: [String], in dataDirectory: URL) throws {
        guard !files.isEmpty else { return }
        try ProcessLock.driveForget.held(in: dataDirectory) {
            try updateLocked(in: dataDirectory) { $0.formUnion(files) }
        }
    }

    static func addIfEnabled(_ files: [String], in directory: URL) throws -> Bool {
        guard !files.isEmpty, GoogleDriveSwitch.isOn(in: directory) else { return false }
        return try ProcessLock.driveForget.held(in: directory) {
            guard GoogleDriveSwitch.isOn(in: directory) else { return false }
            try updateLocked(in: directory) { $0.formUnion(files) }
            return true
        }
    }

    package static func turnOffIfEmpty(in directory: URL, at now: Date = Date()) throws -> Bool {
        try ProcessLock.driveForget.held(in: directory) {
            guard try loadPending(in: directory).isEmpty else { return false }
            try DriveCopiesLeft.mark(in: directory, at: now)
            try GoogleDriveSwitch.set(false, in: directory)
            return true
        }
    }

    package static func turnOffLeavingCopies(in directory: URL) throws {
        try ProcessLock.driveForget.held(in: directory) {
            try DriveCopiesLeft.mark(in: directory)
            try GoogleDriveSwitch.set(false, in: directory)
        }
    }

    package static func turnOffAfterDeletingCopies(in directory: URL) throws {
        try ProcessLock.driveForget.held(in: directory) {
            try GoogleDriveSwitch.set(false, in: directory)
            for name in [fileName, DriveCopiesLeft.fileName] {
                try? FileManager.default.removeItem(at: directory.appendingPathComponent(name))
            }
        }
    }

    public static func pending(in dataDirectory: URL) -> Set<String> {
        (try? loadPending(in: dataDirectory)) ?? []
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
