import Foundation
import RecallStorage
import os

struct AudioSegmentSaver: Sendable {
    let database: RecallDatabase
    let mediaFiles: LazyMediaFiles
    let workFolder: URL
    var busyRetry = BusyRetry.standard
    private let micEnd = OSAllocatedUnfairLock<Date?>(initialState: nil)

    var lastMicEnd: Date? { micEnd.withLock { $0 } }
    func forgetMicEnd() { micEnd.withLock { $0 = nil } }

    static func defaultWorkFolder(for dataDirectory: URL) -> URL {
        FileManager.default.temporaryDirectory
            .appendingPathComponent("recall-audio", isDirectory: true)
            .appendingPathComponent(MediaFolder.id(of: dataDirectory), isDirectory: true)
    }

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
        var pending: MediaRow?
        do {
            let size =
                try FileManager.default.attributesOfItem(
                    atPath: try store.folder.url(for: file).path
                )[.size] as? Int
            let segment = AudioSegment(
                stream: chunk.stream,
                file: file,
                startedAt: chunk.startedAt,
                endedAt: chunk.endedAt,
                bytes: size ?? 0
            )
            pending = .audio(segment)
            let saved = try busyRetry.run { try database.audioSegments.insert(segment) }
            if saved.stream == .mic { micEnd.withLock { $0 = saved.endedAt } }
            return saved
        } catch {
            if !BusyRetry.isBusy(error) {
                try? store.delete(file)
            } else if let pending {
                PendingMediaRows.keepOrRecordLoss(pending, in: store)
            }
            throw error
        }
    }

    func delete(segments: Set<AudioSegment.Identity>) {
        for identity in segments {
            do {
                let removed = try database.inTransaction {
                    let current = try database.audioSegments.segment(id: identity.id)
                    guard current?.identity == identity else { return false }
                    return try database.audioSegments.delete(id: identity.id) != nil
                }
                if removed { try mediaFiles.store().delete(identity.file) }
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
