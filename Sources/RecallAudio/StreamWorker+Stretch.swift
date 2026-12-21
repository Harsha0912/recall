import Foundation

extension StreamWorker {
    func finishStretch() async {
        let generation = stretchGeneration
        await waitUntilIdle()
        guard generation == stretchGeneration, let open = stretch else { return }
        stretch = nil
        await relabel(open, generation: generation)
    }

    func discardBuffered() {
        stretchGeneration &+= 1
        dropQueue()
        earlyTranscripts.removeAll()
        stretch = nil
    }

    func extendStretch(with chunk: AudioChunk) -> SpeechStretch? {
        guard relabeler != nil else { return nil }
        var finished: SpeechStretch?
        if let open = stretch, !open.canTake(chunk) {
            finished = open
            stretch = nil
        }
        if stretch == nil { stretch = SpeechStretch(startedAt: chunk.startedAt) }
        stretch?.append(chunk)
        if let source = chunk.audioSegment?.identity,
            let index = earlyTranscripts.firstIndex(where: { $0.source == source })
        {
            stretch?.transcripts.include(earlyTranscripts.remove(at: index).rows)
        }
        return finished
    }

    func relabel(_ finished: SpeechStretch, generation: Int) async {
        guard let relabeler, generation == stretchGeneration else { return }
        do {
            let records = try relabeler.records(for: finished)
            let turns = try await relabeler.turns(for: finished)
            guard generation == stretchGeneration else { return }
            let result = try relabeler.apply(
                records,
                turns: turns,
                to: finished,
                labels: &labels
            )
            counts.relabeled += result.updated
            if result.updated == result.changes.count {
                fileRows?.include(result.changes)
            }
            counts.relabeledStretches += 1
        } catch is TranscriptSaver.SourceChanged {
            return
        } catch {
            guard generation == stretchGeneration else { return }
            let reason = error.localizedDescription
            logger.error(
                "\(self.stream.rawValue, privacy: .public): relabel: \(reason, privacy: .public)"
            )
        }
    }
}
