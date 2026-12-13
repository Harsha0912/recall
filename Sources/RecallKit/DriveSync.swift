import CryptoKit
import Darwin
import Foundation
import RecallDrive
import RecallStorage
import os

public final class DriveVerificationCache: Sendable {
    fileprivate struct Verification: Sendable {
        let accountID: String
        let local: LocalRecording
        let remote: DriveFile
    }

    fileprivate struct Batch: Sendable {
        var files: [String: Verification] = [:]
        var reused = 0
    }

    fileprivate let batch = OSAllocatedUnfairLock(initialState: Batch())

    public init() {}

    var reusedCount: Int { batch.withLock { $0.reused } }
}

private struct LocalRecording: Equatable, Sendable {
    let device: dev_t
    let inode: ino_t
    let bytes: off_t
    let modifiedSeconds: Int
    let modifiedNanoseconds: Int
    let changedSeconds: Int
    let changedNanoseconds: Int

    init?(_ url: URL) {
        var info = stat()
        guard lstat(url.path, &info) == 0,
            info.st_mode & mode_t(S_IFMT) == mode_t(S_IFREG), info.st_nlink == 1,
            info.st_ctimespec.tv_nsec != 0
        else { return nil }
        device = info.st_dev
        inode = info.st_ino
        bytes = info.st_size
        modifiedSeconds = info.st_mtimespec.tv_sec
        modifiedNanoseconds = info.st_mtimespec.tv_nsec
        changedSeconds = info.st_ctimespec.tv_sec
        changedNanoseconds = info.st_ctimespec.tv_nsec
    }
}

public struct DriveSync: Sendable {
    let drive: DriveClient
    let database: RecallDatabase
    let mediaFiles: LazyMediaFiles
    private let verificationCache: DriveVerificationCache?
    let accountID: String

    public init(
        drive: DriveClient,
        database: RecallDatabase,
        mediaFiles: LazyMediaFiles,
        accountID: String,
        verificationCache: DriveVerificationCache? = nil
    ) {
        self.drive = drive
        self.database = database
        self.mediaFiles = mediaFiles
        self.accountID = accountID
        self.verificationCache = verificationCache
    }

    public func run(freeSpace: Bool = false, now: Date = Date()) async throws -> ArchiveReport {
        let cutoff = now.addingTimeInterval(-MediaSweep.minimumAge)
        let entries = try recordings(through: cutoff, finalizedOnly: true)
        var report = ArchiveReport()
        guard !entries.isEmpty else {
            verificationCache?.batch.withLock { $0 = .init() }
            return report
        }
        let archiver = try await connectedArchiver()
        let stored = Dictionary(grouping: try await drive.list(), by: \.name)
        let dayAgo = now.addingTimeInterval(-24 * 60 * 60)
        let previous = verificationCache?.batch.withLock { $0.files }
        var next = DriveVerificationCache.Batch()
        for entry in entries {
            try Task.checkCancellation()
            guard try entry.exists(in: database) else { continue }
            let file = entry.file
            let copies = stored[file] ?? []
            do {
                guard file.hasPrefix("media/\(entry.kind.rawValue)/") else {
                    throw EncryptedFileError.invalidPath(file)
                }
                let local = try archiver.store.folder.url(for: file)
                if !FileManager.default.fileExists(atPath: local.path) {
                    let receipt = try readReceipt(for: entry, folder: archiver.store.folder)
                    guard copies.count == 1, copies.first == receipt.remote(for: file) else {
                        throw DriveError.uploadMismatch(name: file)
                    }
                    report.alreadyThere.append(file)
                    continue
                }
                let freeing = freeSpace && entry.end <= dayAgo
                let before: LocalRecording?
                if !freeing, previous != nil, next.files.count < 16_384 {
                    before = LocalRecording(try archiver.mediaURL(file))
                    if let cached = previous?[file], cached.accountID == accountID,
                        cached.local == before, copies.count == 1, copies.first == cached.remote
                    {
                        next.files[file] = cached
                        next.reused += 1
                        report.alreadyThere.append(file)
                        continue
                    }
                } else {
                    before = nil
                }
                let remote = try await archiver.verify(file, copies: copies, report: &report)
                if freeing {
                    try await offload(entry, remote: remote, archiver: archiver)
                    report.freedBytes += Int64(entry.bytes)
                } else if let before, before == LocalRecording(local), remote.size == before.bytes {
                    next.files[file] = .init(accountID: accountID, local: before, remote: remote)
                }
            } catch let error as DriveError where error == .signedOut || error == .driveFull {
                throw error
            } catch {
                try Task.checkCancellation()
                report.errors.append("Could not verify a recording.")
            }
        }
        verificationCache?.batch.withLock { [next] in $0 = next }
        return report
    }

    public static func hasReceipt(for file: String, settings: DriveSettings, directory: URL) -> Bool
    {
        guard let local = try? MediaFolder(dataDirectory: directory).url(for: file),
            !FileManager.default.fileExists(atPath: local.path)
        else { return false }
        let parent = directory.appendingPathComponent("drive-receipts")
        let url = parent.appendingPathComponent(hash(Data("\(settings.account)/\(file)".utf8)))
        do {
            let attributes = try FileManager.default.attributesOfItem(atPath: parent.path)
            guard attributes[.type] as? FileAttributeType == .typeDirectory else { return false }
            try MediaArchiver.requireRegular(url)
            return true
        } catch { return false }
    }

    public func restore(_ file: String) async throws {
        guard let entry = try recordings(through: .distantFuture).first(where: { $0.file == file })
        else { throw EncryptedFileError.invalidPath(file) }
        let archiver = try await connectedArchiver()
        _ = try await restore(entry, archiver: archiver)
    }

    public func restoreAll() async throws -> Int {
        let archiver = try await connectedArchiver()
        var count = 0
        var deferred: Error?
        for entry in try recordings(through: .distantFuture) {
            try Task.checkCancellation()
            do {
                if try await restore(entry, archiver: archiver) { count += 1 }
            } catch let error as CocoaError where error.code == .fileReadNoSuchFile {
                deferred = deferred ?? error
            } catch let error as DriveError {
                guard case .uploadMismatch = error else { throw error }
                deferred = deferred ?? error
            } catch let error as EncryptedFileError {
                switch error {
                case .truncated, .damaged, .notEncryptedFile, .unsupportedVersion:
                    deferred = deferred ?? error
                case .keyMissingForExistingMedia, .invalidPath:
                    throw error
                }
            }
        }
        try Task.checkCancellation()
        if let deferred { throw deferred }
        return count
    }

    private func connectedArchiver() async throws -> MediaArchiver {
        try Task.checkCancellation()
        guard !accountID.isEmpty, try await drive.accountID() == accountID else {
            throw DriveError.signedOut
        }
        return MediaArchiver(drive: drive, store: try mediaFiles.store())
    }

    private func offload(_ entry: Entry, remote: DriveFile, archiver: MediaArchiver)
        async throws
    {
        guard remote.size == Int64(entry.bytes), let md5 = remote.md5Checksum else {
            throw DriveError.uploadMismatch(name: entry.file)
        }
        try Task.checkCancellation()
        let data = try await drive.download(id: remote.id)
        try Task.checkCancellation()
        let local = try archiver.mediaURL(entry.file)
        guard data.count == entry.bytes, try Data(contentsOf: local) == data else {
            throw DriveError.uploadMismatch(name: entry.file)
        }
        try archiver.store.forEachChunk(of: entry.file) { _ in try Task.checkCancellation() }
        let receipt = Receipt(id: remote.id, bytes: data.count, md5: md5, hash: Self.hash(data))
        let folder = archiver.store.folder
        let url = try receiptURL(for: entry, folder: folder, create: true)
        try JSONEncoder().encode(receipt).write(to: url, options: .atomic)
        let handle = try FileHandle(forWritingTo: url)
        defer { try? handle.close() }
        try handle.synchronize()
        guard try readReceipt(for: entry, folder: folder) == receipt,
            try Data(contentsOf: archiver.mediaURL(entry.file)) == data
        else { throw DriveError.uploadMismatch(name: entry.file) }
        try database.inTransaction {
            try Task.checkCancellation()
            guard try entry.exists(in: database) else { throw CancellationError() }
            try FileManager.default.removeItem(at: archiver.mediaURL(entry.file))
        }
    }

    private func restore(_ entry: Entry, archiver: MediaArchiver) async throws -> Bool {
        let folder = archiver.store.folder
        let local = try folder.url(for: entry.file)
        if FileManager.default.fileExists(atPath: local.path) {
            let url = try archiver.mediaURL(entry.file)
            let receipt: Receipt
            do {
                receipt = try readReceipt(for: entry, folder: folder)
            } catch let error as CocoaError where error.code == .fileReadNoSuchFile {
                return false
            }
            guard try url.resourceValues(forKeys: [.fileSizeKey]).fileSize == entry.bytes,
                try Self.fileHash(url) == receipt.hash
            else { throw DriveError.uploadMismatch(name: entry.file) }
            try archiver.store.forEachChunk(of: entry.file) { _ in try Task.checkCancellation() }
            return false
        }
        verificationCache?.batch.withLock { $0.files[entry.file] = nil }
        let receipt = try readReceipt(for: entry, folder: folder)
        let data = try await drive.download(id: receipt.id)
        try Task.checkCancellation()
        guard data.count == entry.bytes, Self.hash(data) == receipt.hash else {
            throw DriveError.uploadMismatch(name: entry.file)
        }
        _ = try archiver.mediaURL(entry.file, allowMissing: true)
        let temporary = "media/.\(UUID().uuidString).partial"
        let url = try folder.url(for: temporary)
        try data.write(to: url, options: .withoutOverwriting)
        defer { try? FileManager.default.removeItem(at: url) }
        try FileManager.default.setAttributes([.posixPermissions: 0o600], ofItemAtPath: url.path)
        try archiver.store.forEachChunk(of: temporary) { _ in try Task.checkCancellation() }
        try database.inTransaction {
            try Task.checkCancellation()
            guard try entry.exists(in: database) else { throw CancellationError() }
            try FileManager.default.moveItem(at: url, to: local)
        }
        return true
    }

    private struct Receipt: Codable, Equatable {
        let id: String
        let bytes: Int
        let md5: String
        let hash: String

        func remote(for file: String) -> DriveFile {
            DriveFile(id: id, name: file, size: Int64(bytes), md5Checksum: md5)
        }
    }

    private func readReceipt(for entry: Entry, folder: MediaFolder) throws -> Receipt {
        let url = try receiptURL(for: entry, folder: folder)
        try MediaArchiver.requireRegular(url)
        let receipt: Receipt
        do {
            receipt = try JSONDecoder().decode(Receipt.self, from: Data(contentsOf: url))
        } catch is DecodingError {
            throw DriveError.uploadMismatch(name: entry.file)
        }
        guard receipt.bytes == entry.bytes else {
            throw DriveError.uploadMismatch(name: entry.file)
        }
        return receipt
    }

    private func receiptURL(for entry: Entry, folder: MediaFolder, create: Bool = false) throws
        -> URL
    {
        let directory = folder.dataDirectory.appendingPathComponent("drive-receipts")
        let manager = FileManager.default
        if create, !manager.fileExists(atPath: directory.path) {
            try manager.createDirectory(
                at: directory,
                withIntermediateDirectories: false,
                attributes: [.posixPermissions: 0o700]
            )
        }
        let attributes = try manager.attributesOfItem(atPath: directory.path)
        guard attributes[.type] as? FileAttributeType == .typeDirectory else {
            throw EncryptedFileError.invalidPath("drive-receipts")
        }
        return directory.appendingPathComponent(
            Self.hash(Data("\(DriveSettings(accountID: accountID).account)/\(entry.file)".utf8))
        )
    }

    private static func fileHash(_ url: URL) throws -> String {
        let handle = try FileHandle(forReadingFrom: url)
        defer { try? handle.close() }
        var hash = SHA256()
        while let bytes = try handle.read(upToCount: 1_048_576), !bytes.isEmpty {
            try Task.checkCancellation()
            hash.update(data: bytes)
        }
        return hash.finalize().map { String(format: "%02x", $0) }.joined()
    }

    private static func hash(_ data: Data) -> String {
        SHA256.hash(data: data).map { String(format: "%02x", $0) }.joined()
    }

    private struct Entry {
        let id: Int64
        let file: String
        let bytes: Int
        let end: Date
        let kind: MediaKind

        func exists(in database: RecallDatabase) throws -> Bool {
            switch kind {
            case .audio: try database.audioSegments.segment(id: id)?.file == file
            case .video: try database.video.segment(id: id)?.file == file
            }
        }
    }

    private func recordings(through date: Date, finalizedOnly: Bool = false) throws -> [Entry] {
        let video = try database.video.segments(from: .distantPast, to: date)
        let audio =
            finalizedOnly
            ? try database.audioSegments.transcribedSegments(endedBy: date)
            : try database.audioSegments.segments(from: .distantPast, to: date)
        var entries: [Entry] = []
        for item in video where item.endedAt <= date {
            if let id = item.id {
                entries.append(
                    Entry(
                        id: id,
                        file: item.file,
                        bytes: item.bytes,
                        end: item.endedAt,
                        kind: .video
                    )
                )
            }
        }
        for item in audio where item.endedAt <= date {
            if let id = item.id {
                entries.append(
                    Entry(
                        id: id,
                        file: item.file,
                        bytes: item.bytes,
                        end: item.endedAt,
                        kind: .audio
                    )
                )
            }
        }
        return entries
    }
}
