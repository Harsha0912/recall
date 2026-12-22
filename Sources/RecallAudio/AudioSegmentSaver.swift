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
    var recentClips = RecentClips()
    private static let shortestPart: TimeInterval = 1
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
                if case .audio(let clip) = pending { recentClips.add(clip) }
                guard permission.allows() else {
                    try PendingMediaRows.discard(file, in: store)
                    throw CancellationError()
                }
            } else {
                try? store.delete(file)
            }
            throw error
        }
        recentClips.add(saved)
        guard permission.allows() else {
            if let identity = saved.identity { delete(segments: [identity]) }
            throw CancellationError()
        }
        if saved.stream == .mic { micEnd.withLock { $0 = saved.endedAt } }
        return saved
    }

    func part(of clip: AudioSegment, before end: Date) -> AudioChunk? {
        let length = end.timeIntervalSince(clip.startedAt)
        guard length >= Self.shortestPart,
            var samples = try? EncryptedAudioReader(mediaFiles: mediaFiles).samples(of: clip)
        else { return nil }
        let count = Int(length * Double(AudioChunk.transcriptionSampleRate)) - 1
        samples.removeLast(max(0, samples.count - count))
        return AudioChunk(stream: clip.stream, startedAt: clip.startedAt, samples: samples)
    }

    func waitingForTheirRows(_ speech: PausedSpeech) -> [AudioSegment] {
        guard let store = try? mediaFiles.store() else { return [] }
        return PendingMediaRows.audio(
            startedFrom: speech.start.addingTimeInterval(-StreamWorker.longestClip),
            to: speech.end,
            in: store
        ).filter(speech.includes) + speech.misdated.filter { $0.identity == nil }
    }

    private func write(_ part: AudioChunk) throws -> AudioSegment {
        let store = try mediaFiles.store()
        let file = try store.write(
            try AACFile.encode(part.samples),
            kind: .audio,
            startedAt: part.startedAt,
            fileExtension: "m4a"
        )
        return AudioSegment(
            stream: part.stream,
            file: file,
            startedAt: part.startedAt,
            endedAt: part.endedAt,
            bytes: (try? Self.size(of: file, in: store)) ?? 0
        )
    }

    private static func size(of file: String, in store: EncryptedFileStore) throws -> Int {
        try FileManager.default.attributesOfItem(atPath: store.folder.url(for: file).path)[.size]
            as? Int ?? 0
    }

    func discardWithoutRow(_ clip: AudioSegment) {
        do {
            try PendingMediaRows.discard(clip.file, in: mediaFiles.store())
        } catch {
            AudioLog.logger.error(
                "could not delete dropped audio: \(String(describing: error), privacy: .public)"
            )
        }
    }

    func holds(_ identity: AudioSegment.Identity) -> Bool {
        (try? database.audioSegments.segment(id: identity.id))?.identity == identity
    }

    @discardableResult
    func delete(
        segments: Set<AudioSegment.Identity>,
        keeping parts: [AudioSegment.Identity: AudioChunk] = [:]
    ) -> [AudioChunk] {
        let targets = unfinishedDeletes.withLock { unfinished in
            defer { unfinished = [] }
            return unfinished.union(segments)
        }
        guard !targets.isEmpty else { return [] }
        var failures: [any Error] = []
        for identity in targets {
            do {
                try mediaFiles.store().delete(identity.file)
            } catch {
                failures.append(error)
            }
        }
        var older: [AudioSegment.Identity: AudioSegment] = [:]
        for (identity, part) in parts {
            do {
                older[identity] = try write(part)
            } catch {
                AudioLog.logger.error(
                    "could not keep the older part of a clip: \(String(describing: error), privacy: .public)"
                )
            }
        }
        var kept: [AudioSegment.Identity: AudioSegment] = [:]
        do {
            kept = try database.inTransaction { [older] in
                var kept: [AudioSegment.Identity: AudioSegment] = [:]
                for identity in targets {
                    let hasWords = try database.transcripts.hasTranscript(
                        audioSegmentID: identity.id,
                        from: .distantPast,
                        to: .distantFuture
                    )
                    let row = try database.audioSegments.delete(
                        id: identity.id,
                        matchingFile: identity.file
                    )
                    guard row != nil, !hasWords, let part = older[identity] else { continue }
                    kept[identity] = try database.audioSegments.insert(part)
                }
                return kept
            }
        } catch {
            failures.append(error)
        }
        for (identity, part) in older where kept[identity] == nil {
            try? mediaFiles.store().delete(part.file)
        }
        if !failures.isEmpty {
            unfinishedDeletes.withLock { $0.formUnion(targets) }
            for error in failures {
                AudioLog.logger.error(
                    "could not delete dropped audio: \(String(describing: error), privacy: .public)"
                )
            }
        }
        return kept.compactMap { identity, clip -> AudioChunk? in
            var part = parts[identity]
            part?.audioSegment = clip
            return part
        }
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
