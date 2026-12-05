import Foundation
import RecallCore
import RecallKit
import RecallServer
import RecallStorage

extension AppDelegate {
    func makeSources(context: CaptureContext) throws -> LiveSources {
        let pipeline = try CapturePipeline.live(
            config: context.config,
            store: context.database.moments
        )
        let screenText = ScreenTextSource(
            pipeline: pipeline,
            interval: context.config.captureInterval,
            onReport: { [weak self] report in
                Task { @MainActor in self?.handle(report) }
            }
        )
        let recorders = LiveSources.standard(context: context, screenText: screenText).map {
            AwayAwareSource(wrapping: $0, gate: awayGate) as any CaptureSource
        }
        let meaning = MeaningSetup(tier: context.tier)
        let engine = meaning.engine()
        let search = ServiceSearch(
            database: context.database,
            engine: engine,
            isReady: { meaning.folder.isDownloaded(meaning.model) },
            unavailableReason: { meaning.unavailableReason }
        )
        let unwrapped: [any CaptureSource] = [
            LocalServer(context: context, control: controller.control, searcher: search),
            EmbeddingIndexer(
                database: context.database,
                engine: engine,
                unavailableReason: meaning.unavailableReason
            ),
        ]
        return LiveSources(sources: recorders + unwrapped) { [weak self] request in
            Task { @MainActor in self?.buffersDiscarded(at: request) }
        }
    }

    private func buffersDiscarded(at request: Date) {
        logger.log("delete request: dropped buffered audio, video and screen text state")
        statusWriter.buffersDiscardedAt = request
        statusWriter.write(controller.state)
        refreshSourceLines()
    }
}
