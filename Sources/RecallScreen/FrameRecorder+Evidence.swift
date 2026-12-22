import Foundation
import RecallStorage

extension FrameRecorder {
    nonisolated static func discardedFile(
        of result: Result<SavedSegment, any Error>,
        deferred: VideoSegment?
    ) -> String? {
        switch result {
        case .success(.shareable(let segment, _)): segment.file
        case .success(.localOnly(let movie)): CoverageFiles.witness(forLocalMovie: movie.file)
        case .failure: deferred?.file
        }
    }

    func remove(discarded file: String) async {
        let (queue, database, discarded) = (saveQueue, context.database, discardedVideo)
        let marked = await withCheckedContinuation { continuation in
            queue.async {
                do {
                    try discarded.remove(file, from: database)
                    continuation.resume(returning: true)
                } catch {
                    let files = (try? discarded.files()) ?? []
                    continuation.resume(returning: files.contains(file))
                }
            }
        }
        if !marked { counts.savesLeftAfterDelete += 1 }
        finishRemovals()
    }

    func finishRemovals() {
        guard started, removals == nil, discardsLeft != 0 else { return }
        removals = Task { [weak self, removalInterval] in
            while !Task.isCancelled {
                try? await Task.sleep(for: removalInterval)
                guard !Task.isCancelled, let self, await self.retryRemovals() else { return }
            }
        }
    }

    private func retryRemovals() async -> Bool {
        let (queue, database, discarded) = (saveQueue, context.database, discardedVideo)
        await withCheckedContinuation { continuation in
            queue.async {
                _ = discarded.finish(in: database)
                continuation.resume()
            }
        }
        guard !Task.isCancelled else { return false }
        if discardsLeft == 0 { removals = nil }
        return removals != nil
    }

    var discardedVideo: DiscardedVideo { DiscardedVideo(dataDirectory: context.dataDirectory) }

    var discardsLeft: Int? { try? discardedVideo.files().count }

    var leftAfterDelete: String? {
        guard let count = discardsLeft else {
            return "cannot check for discarded video that still needs removing"
        }
        if count > 0 {
            let videos = count == 1 ? "video is" : "videos are"
            return "\(count) discarded \(videos) still being removed"
        }
        let failed = counts.savesLeftAfterDelete
        guard failed > 0 else { return nil }
        let videos = failed == 1 ? "video" : "videos"
        return "\(failed) discarded \(videos) could not be removed"
    }
}
