import Foundation
import RecallStorage

extension StreamWorker {
    func catchUp() {
        setAside.retriesNext = true
        needsCatchUp = true
        startIfIdle()
    }

    func catchUp(_ segment: AudioSegment) async -> Bool {
        guard let storedAudio, let identity = segment.identity else { return false }
        modelFailure = nil
        lastHeard = nil
        let wasDeferred = deferredSegments.remove(identity) != nil
        do {
            defer { droppedLate.remove(identity) }
            let current = segmentInProgress
            segmentInProgress = identity
            defer { segmentInProgress = current }
            let samples: [Float]
            do {
                samples = try storedAudio.samples(of: segment)
            } catch {
                try saver.requireSource(segment)
                putAside(segment, failure: error, wasDeferred: wasDeferred, unread: true)
                return true
            }
            do {
                let generation = stretchGeneration
                let saved = try await transcribeAndSave(
                    samples,
                    startedAt: segment.startedAt,
                    endedAt: segment.endedAt,
                    audioSegment: segment,
                    dropsOnPause: wasDeferred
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
                settled(identity)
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
                settled(identity)
                return true
            }
            counts.caughtUp += 1
            recovered(identity)
            settled(identity)
            return true
        } catch is TranscriptSaver.SourceChanged {
            settled(identity, succeeded: false)
            return true
        } catch {
            if Self.modelFailure(error) != nil {
                noteModelFailure(error, segment: identity)
            } else if isGone(segment) {
                settled(identity, succeeded: false)
                return true
            } else {
                putAside(segment, failure: error, wasDeferred: wasDeferred, unread: false)
            }
            return false
        }
    }
}
