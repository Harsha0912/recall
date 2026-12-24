import Foundation
import RecallCore
import RecallStorage

extension StreamWorker {
    static let mostWaits = 20
    static let waitLength: TimeInterval = 0.5
    static let longestClip: TimeInterval = 60

    func transcribeWaitingClips(before chunk: AudioChunk) async throws -> Bool {
        guard storedAudio != nil, let clip = chunk.audioSegment, let own = clip.identity else {
            return true
        }
        let earlier = try waitingClips(leadingTo: chunk.startedAt, besides: own)
        droppable[own] = clip
        defer { droppable[own] = nil }
        for clip in earlier where !isDropped(own) {
            if await catchUp(clip) { continue }
            if let modelFailure { throw modelFailure }
            needsCatchUp = true
            let recent = chunk.startedAt.addingTimeInterval(-TranscriptRedactor.carriedSeconds)
            for near in earlier where near != clip && near.endedAt >= recent {
                try await listenOnly(to: near)
            }
            break
        }
        return !isDropped(own)
    }

    private func waitingClips(leadingTo start: Date, besides own: AudioSegment.Identity) throws
        -> [AudioSegment]
    {
        var earlier: [AudioSegment] = []
        var start = start
        while true {
            let clips = try waitingClips(
                of: stream,
                startedBefore: start,
                endedAfter: start,
                excluding: skippedSegments.union([own])
            )
            guard let first = clips.first else { return earlier }
            earlier = clips + earlier
            start = first.startedAt
        }
    }

    func hearOtherSide(of lines: [SpokenLine], from clip: AudioSegment) async throws {
        guard let first = lines.first, let last = lines.last, let own = clip.identity else {
            return
        }
        droppable[own] = clip
        defer { droppable[own] = nil }
        let other: AudioStream = stream == .mic ? .system : .mic
        func isDropped() -> Bool { self.isDropped(own) }
        func unheard() throws -> [AudioSegment] {
            try waitingClips(
                of: other,
                startedBefore: last.startedAt,
                endedAfter: first.startedAt,
                excluding: stoppedWaitingFor
            ).filter { clip in clip.identity.map { !heardWords.hasHeard($0) } ?? false }
        }
        for _ in 0..<Self.mostWaits {
            let clips = Set(try unheard().compactMap(\.identity))
            guard !clips.isEmpty, !isDropped() else { return }
            let inHand = await heardWords.worker(for: other)?.clipsInHand ?? []
            guard !clips.isDisjoint(with: inHand) else { break }
            await wait(Self.waitLength)
        }
        for clip in try unheard() where !isDropped() {
            try await listenOnly(to: clip)
        }
    }

    static func modelFailure(_ error: any Error) -> TranscriptionError? {
        guard let error = error as? TranscriptionError else { return nil }
        switch error {
        case .modelUnavailable, .modelUnreachable, .modelNotLoaded: return error
        default: return nil
        }
    }

    private var clipsInHand: Set<AudioSegment.Identity> {
        Set(queuedClips).union(segmentInProgress.map { [$0] } ?? [])
    }

    private func listenOnly(to clip: AudioSegment) async throws {
        guard let identity = clip.identity, !heardWords.hasHeard(identity) else { return }
        guard !claims.isTaken(identity) else {
            stoppedWaitingFor.insert(identity)
            return
        }
        let deletes = heardWords.deletes(of: clip.stream)
        do {
            guard let storedAudio else { throw CocoaError(.fileNoSuchFile) }
            let words = try await transcriber.words(
                in: storedAudio.samples(of: clip),
                stream: clip.stream,
                startedAt: clip.startedAt
            )
            guard !heardWords.hasHeard(identity), !claims.isTaken(identity) else { return }
            _ = heardWords.hear(
                words,
                stream: clip.stream,
                source: identity,
                deletesBefore: deletes
            )
        } catch {
            if let failure = Self.modelFailure(error) { throw failure }
            stoppedWaitingFor.insert(identity)
        }
    }

    func linesAround(_ lines: [SpokenLine], besides clip: UUID, saved: Bool) throws
        -> [SpokenLine]
    {
        guard let first = lines.first, let last = lines.last else { return [] }
        let heard = heardWords.lines(besides: clip)
        guard saved else { return heard }
        let records = try saver.database.transcripts.segments(
            startedFrom: first.startedAt.addingTimeInterval(-Self.longestClip),
            to: last.startedAt,
            withTextOnly: true
        )
        return records.map { SpokenLine($0) } + heard
    }

    private func waitingClips(
        of stream: AudioStream,
        startedBefore end: Date,
        endedAfter start: Date,
        excluding: Set<AudioSegment.Identity>
    ) throws -> [AudioSegment] {
        try saver.database.transcripts.pendingAudioSegments(
            stream: stream,
            startedFrom: start.addingTimeInterval(-Self.longestClip),
            to: end
        ).filter { clip in
            guard let identity = clip.identity, !excluding.contains(identity) else { return false }
            return clip.endedAt >= start.addingTimeInterval(-TranscriptRedactor.carriedSeconds)
        }
    }
}
