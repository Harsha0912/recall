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
        stretch = nil
    }

    func extendStretch(with chunk: AudioChunk) async {
        guard relabeler != nil else { return }
        if let open = stretch, !open.canTake(chunk) {
            let generation = stretchGeneration
            stretch = nil
            await relabel(open, generation: generation)
            guard generation == stretchGeneration else { return }
        }
        var current = stretch ?? SpeechStretch(startedAt: chunk.startedAt)
        current.append(chunk)
        stretch = current
    }

    private func relabel(_ finished: SpeechStretch, generation: Int) async {
        guard let relabeler else { return }
        do {
            let records = try relabeler.records(for: finished)
            let turns = try await relabeler.turns(for: finished)
            guard generation == stretchGeneration else { return }
            counts.relabeled += try relabeler.apply(
                records,
                turns: turns,
                to: finished,
                labels: &labels
            )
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
