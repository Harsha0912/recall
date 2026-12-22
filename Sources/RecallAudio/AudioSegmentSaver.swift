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
    private let unfinishedDeletes = OSAllocatedUnfairLock<Set<AudioSegment.Identity>>(
        initialState: []
    )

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
        let saved: AudioSegment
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
            saved = try busyRetry.run {
                try permission.check()
                return try database.inTransaction {
                    try permission.check()
                    let inserted = try database.audioSegments.insert(segment)
                    try permission.check()
                    return inserted
                }
            }
        } catch {
            if let pending, BusyRetry.isBusy(error) {
                guard permission.allows() else {
                    try? store.delete(file)
                    throw CancellationError()
                }
                PendingMediaRows.keepOrRecordLoss(pending, in: store)
                guard permission.allows() else {
                    try PendingMediaRows.discard(file, in: store)
                    throw CancellationError()
                }
            } else {
                try? store.delete(file)
            }
            throw error
        }
        guard permission.allows() else {
            if let identity = saved.identity { delete(segments: [identity]) }
            throw CancellationError()
        }
        if saved.stream == .mic { micEnd.withLock { $0 = saved.endedAt } }
        return saved
    }

    func holds(_ identity: AudioSegment.Identity) -> Bool {
        (try? database.audioSegments.segment(id: identity.id))?.identity == identity
    }

    func delete(segments: Set<AudioSegment.Identity>) {
        let targets = unfinishedDeletes.withLock { unfinished in
            defer { unfinished = [] }
            return unfinished.union(segments)
        }
        var failed: Set<AudioSegment.Identity> = []
        func attempt(_ identity: AudioSegment.Identity, _ work: () throws -> Void) {
            do {
                try work()
            } catch {
                failed.insert(identity)
                AudioLog.logger.error(
                    "could not delete dropped audio: \(String(describing: error), privacy: .public)"
                )
            }
        }
        for identity in targets {
            attempt(identity) { try mediaFiles.store().delete(identity.file) }
        }
        for identity in targets {
            attempt(identity) {
                _ = try database.audioSegments.delete(id: identity.id, matchingFile: identity.file)
            }
        }
        unfinishedDeletes.withLock { [failed] in $0.formUnion(failed) }
    }

    func finishDeletes() {
        delete(segments: [])
    }

    func removeLeftovers() {
        let names = (try? FileManager.default.contentsOfDirectory(atPath: workFolder.path)) ?? []
        for name in names {
            try? FileManager.default.removeItem(at: workFolder.appendingPathComponent(name))
        }
    }
}
