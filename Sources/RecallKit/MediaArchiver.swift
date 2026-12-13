import Foundation
import RecallDrive
import RecallStorage

public struct ArchiveReport: Equatable, Sendable {
    public var uploaded: [String] = []
    public var alreadyThere: [String] = []
    public var errors: [String] = []
    public var freedBytes: Int64 = 0

    public var summary: String {
        var line =
            "Archived \(uploaded.count) files to Google Drive. "
            + "\(alreadyThere.count) were there already."
        if freedBytes > 0 {
            let size = ByteCountFormatter.string(fromByteCount: freedBytes, countStyle: .file)
            line += " Freed \(size) on this Mac."
        }
        if let first = errors.first { line += " \(errors.count) errors. \(first)" }
        return line
    }
}

public struct MediaArchiver: Sendable {
    let drive: DriveClient
    let store: EncryptedFileStore

    public init(drive: DriveClient, store: EncryptedFileStore) {
        self.drive = drive
        self.store = store
    }

    public static func files(goingIn report: RetentionReport) -> [String] {
        let budget = report.budget
        let video = report.videoSegments + (budget?.videoSegments ?? [])
        let audio = report.audioSegments + (budget?.audioSegments ?? [])
        return video.map(\.file) + audio.map(\.file)
    }

    public func archive(_ files: [String]) async -> ArchiveReport {
        var report = ArchiveReport()
        do {
            let stored = Dictionary(grouping: try await drive.list(), by: \.name)
            for file in files {
                do {
                    _ = try await verify(file, copies: stored[file] ?? [], report: &report)
                } catch let error as DriveError where error == .signedOut || error == .driveFull {
                    throw error
                } catch {
                    try Task.checkCancellation()
                    report.errors.append("\(file): \(error)")
                }
            }
        } catch {
            report.errors.append("\(error)")
        }
        return report
    }

    func verify(_ file: String, copies: [DriveFile], report: inout ArchiveReport)
        async throws -> DriveFile
    {
        try Task.checkCancellation()
        let url = try mediaURL(file)
        guard copies.count <= 1 else { throw DriveError.uploadMismatch(name: file) }
        let remote: DriveFile
        if let existing = copies.first {
            remote = existing
        } else {
            let snapshot = "media/.\(UUID().uuidString).partial"
            let temporary = try store.folder.url(for: snapshot)
            try FileManager.default.copyItem(at: url, to: temporary)
            defer { try? FileManager.default.removeItem(at: temporary) }
            try Self.requireRegular(temporary)
            try store.forEachChunk(of: snapshot) { _ in try Task.checkCancellation() }
            try Task.checkCancellation()
            remote = try await drive.upload(temporary, name: file)
        }
        try Task.checkCancellation()
        let local = try mediaURL(file)
        let size = try local.resourceValues(forKeys: [.fileSizeKey]).fileSize
        guard remote.name == file, !remote.id.isEmpty,
            let size, size > 0, remote.size == Int64(size),
            try remote.md5Checksum == DriveClient.md5(of: local)
        else { throw DriveError.uploadMismatch(name: file) }
        if copies.isEmpty {
            report.uploaded.append(file)
        } else {
            report.alreadyThere.append(file)
        }
        return remote
    }

    func mediaURL(_ file: String, allowMissing: Bool = false) throws -> URL {
        let url = try store.folder.url(for: file)
        let parts = file.split(separator: "/")
        guard parts.count == 4, parts[2].wholeMatch(of: /[0-9]{4}-[0-9]{2}-[0-9]{2}/) != nil
        else { throw EncryptedFileError.notEncryptedFile }
        let name = parts[3].split(separator: ".", omittingEmptySubsequences: false)
        guard name.count == 3, UUID(uuidString: String(name[0])) != nil, name[2] == "enc",
            (parts[1] == "video" && (name[1] == "mp4" || name[1] == "mov"))
                || (parts[1] == "audio" && name[1] == "m4a")
        else { throw EncryptedFileError.notEncryptedFile }
        var directory = store.folder.dataDirectory
        for component in file.split(separator: "/").dropLast() {
            directory.appendPathComponent(String(component))
            if allowMissing && !FileManager.default.fileExists(atPath: directory.path) {
                try FileManager.default.createDirectory(
                    at: directory,
                    withIntermediateDirectories: false,
                    attributes: [.posixPermissions: 0o700]
                )
            }
            let attributes = try FileManager.default.attributesOfItem(atPath: directory.path)
            guard attributes[.type] as? FileAttributeType == .typeDirectory else {
                throw EncryptedFileError.invalidPath(file)
            }
        }
        if !allowMissing || FileManager.default.fileExists(atPath: url.path) {
            try Self.requireRegular(url)
        }
        return url
    }

    static func requireRegular(_ url: URL) throws {
        let attributes = try FileManager.default.attributesOfItem(atPath: url.path)
        guard attributes[.type] as? FileAttributeType == .typeRegular,
            (attributes[.referenceCount] as? NSNumber)?.intValue == 1
        else { throw EncryptedFileError.notEncryptedFile }
    }
}
