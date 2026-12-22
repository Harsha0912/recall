import Foundation
import RecallStorage
import os

struct AudioSavePermission: Sendable {
    static let standard = AudioSavePermission(automatic: false) { true }

    let automatic: Bool
    let allows: @Sendable () -> Bool

    func check() throws {
        guard allows() else { throw CancellationError() }
    }
}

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

    func save(
        _ chunk: AudioChunk,
        permission: AudioSavePermission = .standard
    ) throws -> AudioSegment {
        try permission.check()
        let store = try mediaFiles.store()
        let encoded = try AACFile.encode(chunk.samples)
        try permission.check()
        let file = try store.write(
            encoded,
            kind: .audio,
            startedAt: chunk.startedAt,
            fileExtension: "m4a"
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
            if !permission.automatic { pending = .audio(segment) }
            let saved = try busyRetry.run {
                try permission.check()
                guard chunk.stream == .system else {
                    return try database.audioSegments.insert(segment)
                }
                return try database.inTransaction {
                    try permission.check()
                    let inserted = try database.audioSegments.insert(segment)
                    try permission.check()
                    return inserted
                }
            }
            if saved.stream == .mic { micEnd.withLock { $0 = saved.endedAt } }
            return saved
        } catch {
            if let pending, BusyRetry.isBusy(error) {
                guard permission.allows() else {
                    try? store.delete(file)
                    throw CancellationError()
                }
                PendingMediaRows.keepOrRecordLoss(pending, in: store)
            } else {
                try? store.delete(file)
            }
            throw error
        }
    }

    func holds(_ identity: AudioSegment.Identity) -> Bool {
        (try? database.audioSegments.segment(id: identity.id))?.identity == identity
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
}
