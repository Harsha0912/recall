import Foundation
import RecallStorage

extension StreamWorker {
    func catchUpOneSegment() async -> Bool {
        guard storedAudio != nil else { return false }
        if setAside.round == nil { setAside.startRound() }
        do {
            guard let segment = try nextWaitingClip() else { return await finishRound() }
            if try await holdBack(segment) { return true }
            if await catchUp(segment) { return true }
            if modelFailure != nil { return stopRound() }
            guard let round = setAside.round,
                round.failuresInARow >= SetAside.mostFailuresInARow
            else { return true }
            return await finishRound()
        } catch {
            if Self.modelFailure(error) != nil {
                noteModelFailure(error, segment: nil)
            } else {
                record(failure: error.localizedDescription)
                modelRetry.tryAgainLater()
            }
            return stopRound()
        }
    }

    func putAside(_ segment: AudioSegment, failure: any Error, wasDeferred: Bool, unread: Bool) {
        guard let identity = segment.identity else { return }
        if wasDeferred { deferredSegments.insert(identity) }
        let isRepeat = setAside.clips[identity] != nil
        setAside.put(segment, identity, unread: unread)
        if lastHeard == identity {
            setAside.release(identity)
        } else {
            setAside.round?.failed.insert(identity)
        }
        if !unread { setAside.round?.failuresInARow += 1 }
        if setAside.round == nil {
            setAside.retriesNext = true
            needsCatchUp = true
        }
        recordOnce(
            failure: failure.localizedDescription,
            segment: identity,
            isRepeat: isRepeat
        )
    }

    func settled(_ identity: AudioSegment.Identity?, succeeded: Bool = true) {
        if let identity { setAside.remove(identity) }
        if succeeded { noteSuccess() }
    }

    func isGone(_ segment: AudioSegment) -> Bool {
        do {
            try saver.requireSource(segment)
            return false
        } catch {
            return error is TranscriptSaver.SourceChanged
        }
    }

    func noteModelFailure(_ error: any Error, segment: AudioSegment.Identity?) {
        modelFailure = Self.modelFailure(error)
        if case TranscriptionError.modelUnreachable = error {
            recordOnce(failure: error.localizedDescription, segment: segment)
            modelRetry.modelUnreachable()
        } else {
            record(failure: error.localizedDescription, segment: segment)
            modelRetry.modelUnavailable()
        }
    }

    func listenToClipsSetAside(before start: Date) async throws {
        for clip in setAside.toHear(before: start) {
            try await listenOnly(to: clip)
            guard let identity = clip.identity, heardWords.hasHeard(identity) else { continue }
            setAside.release(identity)
            needsCatchUp = true
        }
    }

    private func noteSuccess() {
        if setAside.succeeded() { needsCatchUp = true }
    }

    private func nextWaitingClip() throws -> AudioSegment? {
        try saver.database.transcripts.pendingAudioSegments(
            stream: stream,
            excluding: skippedSegments.union(setAside.waiting),
            limit: 1
        ).first ?? setAside.nextRetry()
    }

    func holdBack(_ segment: AudioSegment) async throws -> Bool {
        guard let identity = segment.identity, let blocker = setAside.blocker(of: segment),
            let behind = blocker.identity
        else { return false }
        let deletes = heardWords.deletes(of: stream)
        guard let lines = try await words(in: segment) else { return false }
        if skippedSegments.contains(identity) {
            _ = heardWords.hear(
                lines.compactMap { transcriber.redactor.maskingCue(from: $0) },
                stream: stream,
                source: identity,
                deletesBefore: deletes
            )
            setAside.remove(identity)
            return true
        }
        guard let first = lines.first, setAside.clips[behind] != nil,
            SetAside.leads(blocker, to: first.startedAt)
        else { return false }
        let clip = heardWords.hear(
            lines,
            stream: stream,
            source: identity,
            deletesBefore: deletes
        )
        let known = try linesAround([first], besides: clip, saved: true)
        if known.contains(where: { line in
            line.stream == stream && line.startedAt >= blocker.startedAt
                && line.startedAt < first.startedAt
        }) {
            return false
        }
        setAside.hold(segment, behind: behind)
        noteSuccess()
        return true
    }

    private func words(in segment: AudioSegment) async throws -> [SpokenLine]? {
        do {
            guard let storedAudio else { return nil }
            return try await transcriber.words(
                in: storedAudio.samples(of: segment),
                stream: segment.stream,
                startedAt: segment.startedAt
            )
        } catch {
            if let failure = Self.modelFailure(error) { throw failure }
            return nil
        }
    }

    private func stopRound() -> Bool {
        setAside.round = nil
        return false
    }

    private func finishRound() async -> Bool {
        guard var round = setAside.round else { return false }
        if !round.succeeded, let held = setAside.heldClip(behind: round.failed) {
            round.succeeded = (try? await words(in: held)) != nil
        }
        setAside.round = nil
        let waitingBefore = setAside.waiting
        if round.succeeded {
            setAside.countTries(of: round.failed)
        } else if round.failuresInARow > 0 {
            setAside.mayBeBroken = true
        }
        if !setAside.clips.isEmpty { modelRetry.tryAgainLater() }
        return setAside.waiting != waitingBefore
    }
}
