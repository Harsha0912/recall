import Foundation
import RecallStorage

extension StreamWorker {
    func catchUp() {
        needsCatchUp = true
        startIfIdle()
    }

    func catchUpOneSegment() async -> Bool {
        guard let storedAudio else { return false }
        var attempted: AudioSegment.Identity?
        do {
            let pending = try saver.database.transcripts.pendingAudioSegments(
                stream: stream,
                excluding: skippedSegments,
                limit: 1
            )
            guard let segment = pending.first, let identity = segment.identity else { return false }
            let wasDeferred = deferredSegments.remove(identity) != nil
            attempted = identity
            segmentInProgress = identity
            defer { segmentInProgress = nil }
            let samples: [Float]
            do {
                samples = try storedAudio.samples(of: segment)
            } catch {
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
                recovered(identity)
                return true
            }
            counts.caughtUp += 1
            recovered(identity)
            return true
        } catch is TranscriptSaver.SourceChanged {
            return true
        } catch {
            switch error {
            case TranscriptionError.modelUnreachable:
                recordOnce(failure: error.localizedDescription, segment: attempted)
                modelRetry.modelUnreachable()
            case TranscriptionError.modelUnavailable:
                record(failure: error.localizedDescription, segment: attempted)
                modelRetry.modelUnavailable()
            default:
                record(failure: error.localizedDescription, segment: attempted)
            }
            return false
        }
    }
}
