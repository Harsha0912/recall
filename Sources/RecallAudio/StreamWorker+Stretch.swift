import Foundation

// Relabelling finished stretches: the audio since the last break is kept,
// and when the stretch closes the offline diarizer labels all of it at once.

extension StreamWorker {
    /// Waits for the queue to empty, then labels the open stretch again with
    /// the offline diarizer. The recorder calls this when it stops or pauses.
    func finishStretch() async {
        await waitUntilIdle()
        if let open = stretch {
            stretch = nil
            await relabel(open)
        }
    }

    /// Forgets the queued chunks and the open stretch without labelling it.
    /// Callers waiting for room carry on.
    func discardBuffered() {
        dropQueue()
        stretch = nil
    }

    /// Adds the chunk to the open stretch, first closing and relabelling the
    /// stretch if the chunk does not follow on from it.
    func extendStretch(with chunk: AudioChunk) async {
        guard relabeler != nil else { return }
        if let open = stretch, !open.canTake(chunk) {
            stretch = nil
            await relabel(open)
        }
        var current = stretch ?? SpeechStretch(startedAt: chunk.startedAt)
        current.append(chunk)
        stretch = current
    }

    /// A failed relabel keeps the live names, so it is logged but does not
    /// count as a failed chunk.
    func relabel(_ finished: SpeechStretch) async {
        guard let relabeler else { return }
        do {
            let turns = try await relabeler.turns(for: finished)
            counts.relabeled += try relabeler.apply(turns, to: finished, labels: &labels)
            counts.relabeledStretches += 1
        } catch {
            let reason = error.localizedDescription
            logger.error(
                "\(self.stream.rawValue, privacy: .public): relabel: \(reason, privacy: .public)"
            )
        }
    }
}
