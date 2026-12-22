import Foundation
import RecallCore
import RecallStorage

extension StreamWorker {
    static let mostWaits = 20
    static let waitLength: TimeInterval = 0.5
    static let mostPasses = 3
    static let waitsAfterRunningOut = 4
    static let answerTime: TimeInterval = 2
    static let longestLead: TimeInterval = 60
    private static let longestClip: TimeInterval = 60

    func transcribeWaitingClips(before chunk: AudioChunk) async throws -> Bool {
        guard storedAudio != nil, let own = chunk.audioSegment?.identity else { return true }
        let (earlier, older) = try waitingClips(leadingTo: chunk.startedAt, besides: own)
        droppable.insert(own)
        defer { droppable.remove(own) }
        if !older.isEmpty { needsCatchUp = true }
        for clip in older where !droppedLate.contains(own) { try await listenOnly(to: clip) }
        for clip in earlier where !droppedLate.contains(own) {
            if await catchUp(clip) { continue }
            if let modelFailure { throw modelFailure }
            needsCatchUp = true
            let recent = chunk.startedAt.addingTimeInterval(-TranscriptRedactor.carriedSeconds)
            for near in earlier where near != clip && near.endedAt >= recent {
                try await listenOnly(to: near)
            }
            break
        }
        return !droppedLate.contains(own)
    }

    private func waitingClips(leadingTo start: Date, besides own: AudioSegment.Identity) throws
        -> (earlier: [AudioSegment], older: [AudioSegment])
    {
        var earlier: [AudioSegment] = []
        let oldest = start.addingTimeInterval(-Self.longestLead)
        var start = start
        while true {
            let clips = try waitingClips(
                of: stream,
                startedBefore: start,
                endedAfter: start,
                excluding: skippedSegments.union([own])
            )
            let near = clips.filter { $0.endedAt >= oldest }
            earlier = near + earlier
            guard let first = near.first, near.count == clips.count else {
                return (earlier, clips.filter { $0.endedAt < oldest })
            }
            start = first.startedAt
        }
    }

    func hearOtherSide(
        of lines: [SpokenLine],
        droppable own: AudioSegment.Identity?
    ) async throws -> (heard: OtherSide?, isKnown: Bool) {
        guard let first = lines.first, let last = lines.last else { return (nil, true) }
        if let own { droppable.insert(own) }
        defer { if let own { droppable.remove(own) } }
        let span = OtherSide.Span(
            stream: stream == .mic ? .system : .mic,
            from: first.startedAt,
            to: last.startedAt,
            own: own
        )
        var waits = otherSideIsLate ? Self.waitsAfterRunningOut : Self.mostWaits
        for _ in 0..<Self.mostPasses {
            let (unsaved, isKnown) = try await hearUnsavedSpeech(in: span, waits: &waits)
            try await hearSavedClips(in: span, besides: unsaved, waits: &waits)
            guard !isDropped(span), let unsaved else { return (nil, isKnown) }
            if unsaved.isAllowed() { return (unsaved, unsaved.isComplete) }
        }
        return (nil, false)
    }

    private func isDropped(_ span: OtherSide.Span) -> Bool {
        span.own.map(droppedLate.contains) ?? false
    }

    private func hearUnsavedSpeech(in span: OtherSide.Span, waits: inout Int) async throws
        -> (heard: OtherSide?, isKnown: Bool)
    {
        guard let recorder = heardWords.recorder(for: span.stream) else { return (nil, true) }
        let start = span.from.addingTimeInterval(-OtherSide.lookBack)
        while !isDropped(span) {
            let answerTime = min(Self.answerTime, Double(max(waits, 1)) * Self.waitLength)
            var cost = 1
            var unanswered = false
            switch await recorder.unsettledSpeech(
                from: start,
                before: span.to,
                within: answerTime
            ) {
            case .settled:
                otherSideIsLate = false
                return (nil, true)
            case .waiting: break
            case .heard(let speech):
                if let heard = try await listenOnce(to: speech, before: span.to) {
                    otherSideIsLate = false
                    return (heard, true)
                }
            case nil:
                cost = Int(answerTime / Self.waitLength)
                unanswered = true
            }
            guard waits > 0 else {
                waitsRunOut += 1
                otherSideIsLate = true
                return (nil, false)
            }
            waits -= cost
            if !unanswered { await wait(Self.waitLength) }
        }
        return (nil, false)
    }

    private func listenOnce(to speech: [UnsavedSpeech], before end: Date) async throws
        -> OtherSide?
    {
        var lines: [SpokenLine] = []
        var clipStarts: [Date] = []
        var isComplete = true
        for clip in speech {
            guard clip.isAllowed() else { return nil }
            do {
                let words = try await transcriber.words(
                    in: clip.samples,
                    stream: clip.stream,
                    startedAt: clip.startedAt
                )
                lines += words
                if words.isEmpty { isComplete = false }
                clipStarts.append(clip.clipStart)
            } catch {
                isComplete = false
                if let failure = Self.modelFailure(error) { throw failure }
            }
        }
        let checks = speech.map(\.isAllowed)
        let heard = OtherSide(
            lines: lines.filter { $0.startedAt < end },
            clipStarts: clipStarts,
            isComplete: isComplete,
            isAllowed: { checks.allSatisfy { $0() } }
        )
        return heard.isAllowed() ? heard : nil
    }

    private func hearSavedClips(
        in span: OtherSide.Span,
        besides unsaved: OtherSide?,
        waits: inout Int
    ) async throws {
        while true {
            let clips = Set(try unheardClips(in: span, besides: unsaved).compactMap(\.identity))
            guard !clips.isEmpty, !isDropped(span) else { return }
            let inHand = await heardWords.worker(for: span.stream)?.clipsInHand ?? []
            guard waits > 0, !clips.isDisjoint(with: inHand) else { break }
            waits -= 1
            await wait(Self.waitLength)
        }
        for clip in try unheardClips(in: span, besides: unsaved) where !isDropped(span) {
            try await listenOnly(to: clip)
        }
    }

    private func unheardClips(in span: OtherSide.Span, besides unsaved: OtherSide?) throws
        -> [AudioSegment]
    {
        try waitingClips(
            of: span.stream,
            startedBefore: span.to,
            endedAfter: span.from,
            excluding: stoppedWaitingFor
        ).filter { clip in
            guard let identity = clip.identity, !heardWords.hasHeard(identity) else { return false }
            return unsaved?.includes(clip) != true
        }
    }

    static func modelFailure(_ error: any Error) -> TranscriptionError? {
        guard let error = error as? TranscriptionError, case .modelUnavailable = error else {
            return nil
        }
        return error
    }

    private var clipsInHand: Set<AudioSegment.Identity> {
        Set(queuedClips).union(segmentInProgress.map { [$0] } ?? [])
    }

    private func listenOnly(to clip: AudioSegment) async throws {
        guard let identity = clip.identity, !heardWords.hasHeard(identity) else { return }
        let deletes = heardWords.deletes(of: clip.stream)
        do {
            guard let storedAudio else { throw CocoaError(.fileNoSuchFile) }
            let words = try await transcriber.words(
                in: storedAudio.samples(of: clip),
                stream: clip.stream,
                startedAt: clip.startedAt
            )
            guard !heardWords.hasHeard(identity) else { return }
            if words.isEmpty {
                heardWords.lost(clip.stream, from: clip.startedAt, to: clip.endedAt)
            }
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
        let oldest = first.startedAt.addingTimeInterval(-Self.longestClip)
        let records = try saver.database.transcripts.segments(
            startedFrom: oldest,
            to: last.startedAt,
            withTextOnly: true
        )
        return records.map { SpokenLine($0) } + heard.filter { $0.startedAt >= oldest }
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
