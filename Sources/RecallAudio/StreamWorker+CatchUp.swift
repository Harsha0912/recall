import Foundation
import RecallStorage

extension StreamWorker {
    static let settlingTime: TimeInterval = 60

    func catchUp() {
        needsCatchUp = true
        startIfIdle()
    }

    func catchUpSettled() {
        needsSettledCatchUp = true
        startIfIdle()
    }

    func catchUpOneSegment(settledOnly: Bool = false) async -> Bool {
        guard storedAudio != nil else { return false }
        do {
            let pending = try saver.database.transcripts.pendingAudioSegments(
                stream: stream,
                excluding: skippedSegments,
                limit: 1
            )
            guard let segment = pending.first else { return false }
            if settledOnly, abs(now().timeIntervalSince(segment.endedAt)) < Self.settlingTime {
                modelRetry.tryAgainLater()
                return false
            }
            return await catchUp(segment)
        } catch {
            record(failure: error.localizedDescription)
            return false
        }
    }

    func catchUp(_ segment: AudioSegment) async -> Bool {
        guard let storedAudio, let identity = segment.identity else { return false }
        guard !claims.isTaken(identity) else {
            skippedSegments.insert(identity)
            return true
        }
        modelFailure = nil
        do {
            let wasDeferred = deferredSegments.remove(identity) != nil
            defer { droppedLate.remove(identity) }
            let current = segmentInProgress
            segmentInProgress = identity
            defer { segmentInProgress = current }
            let samples: [Float]
            do {
                samples = try storedAudio.samples(of: segment)
            } catch {
                guard !claims.isTaken(identity) else {
                    skippedSegments.insert(identity)
                    return true
                }
                try saver.requireSource(segment)
                skippedSegments.insert(identity)
                record(failure: error.localizedDescription)
                return true
            }
            do {
                let generation = stretchGeneration
                let saved = try await transcribeAndSave(
                    samples,
                    startedAt: segment.startedAt,
                    endedAt: segment.endedAt,
                    audioSegment: segment
                )
                if relabeler != nil, !saved.isEmpty, generation == stretchGeneration {
                    if stretch?.sources.contains(where: { $0.identity == identity }) == true {
                        stretch?.transcripts.include(saved)
                    } else if !wasDeferred {
                        var rows = TranscribedRows()
                        rows.include(saved)
                        earlyTranscripts[identity] = rows
                    }
                }
            } catch TranscriptionError.noTextForSound where wasDeferred {
                skippedSegments.insert(identity)
                recovered(identity)
                return true
            } catch TranscriptionError.noTextForSound {
                try saver.save(
                    [],
                    stream: stream,
                    audioSegment: segment,
                    startedAt: segment.startedAt,
                    endedAt: segment.endedAt
                )
                claims.gotWords(identity)
                recovered(identity)
                return true
            }
            counts.caughtUp += 1
            recovered(identity)
            return true
        } catch is TranscriptSaver.SourceChanged {
            return true
        } catch {
            modelFailure = Self.modelFailure(error)
            switch error {
            case TranscriptionError.modelUnreachable, TranscriptionError.modelNotLoaded:
                recordOnce(failure: error.localizedDescription, segment: identity)
                modelRetry.modelUnreachable()
            case TranscriptionError.modelUnavailable:
                record(failure: error.localizedDescription, segment: identity)
                modelRetry.modelUnavailable()
            default:
                record(failure: error.localizedDescription, segment: identity)
            }
            return false
        }
    }
}
