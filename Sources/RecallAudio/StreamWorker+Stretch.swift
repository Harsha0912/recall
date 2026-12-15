import Foundation

extension StreamWorker {
    func finishStretch() async {
        await waitUntilIdle()
        if let open = stretch {
            stretch = nil
            await relabel(open)
        }
    }

    func discardBuffered() {
        dropQueue()
        stretch = nil
    }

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

    func relabel(_ finished: SpeechStretch) async {
        guard let relabeler else { return }
        do {
            let records = try relabeler.records(for: finished)
            let turns = try await relabeler.turns(for: finished)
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
            let reason = error.localizedDescription
            logger.error(
                "\(self.stream.rawValue, privacy: .public): relabel: \(reason, privacy: .public)"
            )
        }
    }
}
