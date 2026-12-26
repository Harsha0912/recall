import Darwin
import Foundation

package struct DiscardedVideo: Sendable {
    package static let folderName = "discarded-video"

    private let folder: MediaFolder

    package init(dataDirectory: URL) {
        folder = MediaFolder(dataDirectory: dataDirectory)
    }

    private var root: URL {
        folder.dataDirectory.appendingPathComponent(Self.folderName, isDirectory: true)
    }

    package func files() throws -> [String] {
        guard try isFolder() else { return [] }
        return try FileManager.default.contentsOfDirectory(atPath: root.path)
            .compactMap(Self.file(forMarker:)).sorted()
    }

    package func remove(_ file: String, from database: RecallDatabase) throws {
        let marker = try markerURL(for: file)
        let marked = (try? mark(marker)) != nil
        let unlinked = Result { try unlink(file) }
        if !marked { try? mark(marker) }
        try finish([file: unlinked], in: database)
        try unlinked.get()
    }

    package func finish(in database: RecallDatabase) -> (removed: Int, errors: [String]) {
        do {
            var unlinked: [String: Result<Void, any Error>] = [:]
            for file in try files() {
                unlinked[file] = Result { try unlink(file) }
            }
            guard !unlinked.isEmpty else { return (0, []) }
            try finish(unlinked, in: database)
            let errors = unlinked.values.compactMap { result -> String? in
                guard case .failure(let error) = result else { return nil }
                return "discarded video: \(error)"
            }
            return (unlinked.count - errors.count, errors)
        } catch {
            return (0, ["discarded video: \(error)"])
        }
    }

    private func finish(
        _ unlinked: [String: Result<Void, any Error>],
        in database: RecallDatabase
    ) throws {
        try database.deleteDropped {
            DeletedRows(
                video: try unlinked.keys.flatMap { file in
                    try database.video.deleteSegments(file: file).map(\.file)
                }
            )
        }
        for (file, result) in unlinked where (try? result.get()) != nil {
            let marker = try markerURL(for: file)
            if try isFolder() { _ = try PendingMediaRows.unlinkPending(marker) }
        }
    }

    private func isFolder() throws -> Bool {
        var entry = stat()
        guard lstat(root.path, &entry) == 0 else {
            guard errno != ENOENT else { return false }
            throw POSIXError(POSIXErrorCode(rawValue: errno) ?? .EIO)
        }
        return entry.st_mode & S_IFMT == S_IFDIR
    }

    private func mark(_ marker: URL) throws {
        try FileManager.default.createDirectory(
            at: root,
            withIntermediateDirectories: true,
            attributes: [.posixPermissions: 0o700]
        )
        let descriptor = Darwin.open(marker.path, O_CREAT | O_WRONLY | O_CLOEXEC, 0o600)
        guard descriptor >= 0 else {
            throw POSIXError(POSIXErrorCode(rawValue: errno) ?? .EIO)
        }
        Darwin.close(descriptor)
    }

    private func unlink(_ file: String) throws {
        let coverage = CoverageFiles(dataDirectory: folder.dataDirectory).folder
        let targets: [(MediaFolder, String?)] = [
            (folder, PendingMediaRows.sidecarPath(for: file)),
            (folder, file),
            (coverage, CoverageFiles.localPath(forWitness: file)),
            (coverage, CoverageFiles.pagePath(forWitness: file)),
        ]
        var failure: (any Error)?
        for (folder, path) in targets {
            guard let path else { continue }
            do {
                try folder.delete(path)
            } catch {
                failure = failure ?? error
            }
        }
        if let failure { throw failure }
    }

    private func markerURL(for file: String) throws -> URL {
        guard let name = WitnessName(file) else { throw EncryptedFileError.invalidPath(file) }
        return root.appendingPathComponent("\(name.day).\(name.id)", isDirectory: false)
    }

    private static func file(forMarker marker: String) -> String? {
        let parts = marker.split(separator: ".", omittingEmptySubsequences: false)
        guard parts.count == 2 else { return nil }
        let leaf = "\(parts[1]).mp4.\(EncryptedFileFormat.fileExtension)"
        let file = [MediaFolder.folderName, MediaKind.video.rawValue, String(parts[0]), leaf]
            .joined(separator: "/")
        return WitnessName(file) == nil ? nil : file
    }
}

extension VideoStore {
    @discardableResult
    func deleteSegments(file: String) throws -> [VideoSegment] {
        try database.locked {
            let statement = try database.prepare(
                "DELETE FROM video_segments WHERE file = ?1 RETURNING \(Self.segmentColumns)"
            )
            try statement.bind(file, at: 1)
            return dropped(try Self.segments(from: statement))
        }
    }

    func keptSQL(_ column: String) throws -> String {
        guard let coverage else { return "1" }
        let files = try DiscardedVideo(dataDirectory: coverage.dataDirectory).files()
        guard !files.isEmpty else { return "1" }
        let list = files.map { "'\($0)'" }.joined(separator: ", ")
        guard column != "file" else { return "file NOT IN (\(list))" }
        return "\(column) NOT IN (SELECT id FROM video_segments WHERE file IN (\(list)))"
    }
}
