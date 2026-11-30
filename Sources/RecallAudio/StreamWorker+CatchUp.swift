import Foundation
import RecallStorage

// Catching up on saved audio that has no transcript yet: chunks that waited
// on disk while the queue was full, and audio from earlier runs or from a
// time the model could not load.

extension StreamWorker {
    /// Starts a catch-up pass over saved audio, if one is not running.
    func catchUp() {
        needsCatchUp = true
        startIfIdle()
    }

    /// Transcribes the oldest pending segment of this stream. Returns false
    /// when there is nothing left, or when it should stop for now because the
    /// model or the database failed (the next chunk tries again).
    func catchUpOneSegment() async -> Bool {
        guard let storedAudio else { return false }
        do {
            let pending = try saver.database.transcripts.pendingAudioSegments(
                stream: stream,
                excluding: skippedSegments,
                limit: 1
            )
            guard let segment = pending.first, let id = segment.id else { return false }
            deferredSegments.remove(id)
            segmentInProgress = id
            defer { segmentInProgress = nil }
            let samples: [Float]
            do {
                samples = try storedAudio.samples(of: segment)
            } catch {
                // A missing or damaged file will not get better; skip it.
                skippedSegments.insert(id)
                record(failure: error.localizedDescription)
                return true
            }
            do {
                try await transcribeAndSave(
                    samples,
                    startedAt: segment.startedAt,
                    endedAt: segment.endedAt,
                    audioSegmentID: id
                )
            } catch TranscriptionError.noTextForSound {
                skippedSegments.insert(id)
                return true
            }
            counts.caughtUp += 1
            return true
        } catch {
            record(failure: error.localizedDescription)
            return false
        }
    }
}
