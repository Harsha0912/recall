import CryptoKit
import Foundation
import RecallStorage

/// Saves one finished chunk: compresses it, encrypts it into the media
/// folder, and adds its row to `audio_segments`.
///
/// The compressed file has to exist as a plain file for a moment, because
/// AVFoundation writes `.m4a` files to disk, not to memory. It goes in a
/// folder only this user can open (0700) and is deleted as soon as the
/// encrypted copy is written, whether or not that worked.
struct AudioSegmentSaver: Sendable {
    let database: RecallDatabase
    let mediaFiles: LazyMediaFiles
    /// Where the plain `.m4a` lives while it is encrypted.
    let workFolder: URL

    /// `$TMPDIR/recall-audio/<id>`, inside the user's own temp folder. The
    /// id comes from the data folder's path, so a second Recall recording
    /// into another data folder (a test build, say) never clears this
    /// one's files at start.
    static func defaultWorkFolder(for dataDirectory: URL) -> URL {
        let digest = SHA256.hash(data: Data(dataDirectory.standardizedFileURL.path.utf8))
        let id = digest.prefix(8).map { String(format: "%02x", $0) }.joined()
        return FileManager.default.temporaryDirectory
            .appendingPathComponent("recall-audio", isDirectory: true)
            .appendingPathComponent(id, isDirectory: true)
    }

    /// Saves `chunk` and returns its new row.
    func save(_ chunk: AudioChunk) throws -> AudioSegment {
        try prepareWorkFolder()
        let plainURL = workFolder.appendingPathComponent(
            "\(UUID().uuidString).\(AACFileWriter.fileExtension)"
        )
        defer { try? FileManager.default.removeItem(at: plainURL) }
        try AACFileWriter.write(chunk.samples, to: plainURL)

        let store = try mediaFiles.store()
        let file = try store.write(
            contentsOf: plainURL,
            kind: .audio,
            startedAt: chunk.startedAt,
            fileExtension: AACFileWriter.fileExtension
        )
        do {
            let size =
                try FileManager.default.attributesOfItem(
                    atPath: try store.folder.url(for: file).path
                )[.size] as? Int
            return try database.audioSegments.insert(
                AudioSegment(
                    stream: chunk.stream,
                    file: file,
                    startedAt: chunk.startedAt,
                    endedAt: chunk.endedAt,
                    bytes: size ?? 0
                )
            )
        } catch {
            // No row points at the file, so nobody could ever delete it.
            try? store.delete(file)
            throw error
        }
    }

    /// Deletes plain files a crash may have left behind. Called at start.
    /// Deletes these saved clips, rows first, then files. Pause calls it
    /// for audio that was dropped before it was transcribed. A failure is
    /// logged; the catch-up skips those segments for the rest of the session.
    func delete(segmentIDs: [Int64]) {
        for id in segmentIDs {
            do {
                guard let segment = try database.audioSegments.delete(id: id) else { continue }
                try mediaFiles.store().delete(segment.file)
            } catch {
                AudioLog.logger.error(
                    "could not delete dropped audio: \(String(describing: error), privacy: .public)"
                )
            }
        }
    }

    func removeLeftovers() {
        let names = (try? FileManager.default.contentsOfDirectory(atPath: workFolder.path)) ?? []
        for name in names {
            try? FileManager.default.removeItem(at: workFolder.appendingPathComponent(name))
        }
    }

    /// Makes the work folder if needed and keeps it at 0700.
    private func prepareWorkFolder() throws {
        try FileManager.default.createDirectory(
            at: workFolder,
            withIntermediateDirectories: true,
            attributes: [.posixPermissions: 0o700]
        )
        try FileManager.default.setAttributes(
            [.posixPermissions: 0o700],
            ofItemAtPath: workFolder.path
        )
    }
}
