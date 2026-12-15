import Foundation
import RecallStorage

extension StreamWorker {
    func catchUp() {
        needsCatchUp = true
        startIfIdle()
    }

    func catchUpOneSegment() async -> Bool {
        guard let storedAudio else { return false }
        do {
            let pending = try saver.database.transcripts.pendingAudioSegments(
                stream: stream,
                excluding: skippedSegments,
                limit: 1
            )
            guard let segment = pending.first, let id = segment.id else { return false }
            let wasDeferred = deferredSegments.remove(id) != nil
            segmentInProgress = id
            defer { segmentInProgress = nil }
            let samples: [Float]
            do {
                samples = try storedAudio.samples(of: segment)
            } catch {
                try saver.requireSource(segment)
                skippedSegments.insert(id)
                record(failure: error.localizedDescription)
                return true
            }
            do {
                try await transcribeAndSave(
                    samples,
                    startedAt: segment.startedAt,
                    endedAt: segment.endedAt,
                    audioSegment: segment
                )
            } catch TranscriptionError.noTextForSound where wasDeferred {
                skippedSegments.insert(id)
                return true
            } catch TranscriptionError.noTextForSound {
                try saver.save(
                    [],
                    stream: stream,
                    audioSegment: segment,
                    startedAt: segment.startedAt,
                    endedAt: segment.endedAt
                )
                return true
            }
            counts.caughtUp += 1
            return true
        } catch is TranscriptSaver.SourceChanged {
            return true
        } catch {
            record(failure: error.localizedDescription)
            return false
        }
    }
}
