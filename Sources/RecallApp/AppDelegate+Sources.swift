import Foundation
import RecallCore
import RecallKit
import RecallServer
import RecallStorage

/// Builds the list of sources the app runs, and handles a request from
/// `recall delete` to drop what they hold in memory.
extension AppDelegate {
    /// Every source the app runs. The recorders are wrapped so they also
    /// pause while the screen is locked. The server and the meaning index
    /// record nothing, so they keep running.
    ///
    /// The index and the server share one embedding engine, so the model's
    /// memory is held once. The server uses it only once the index has
    /// downloaded the model; until then its searches run as keyword.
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

    /// `recall delete` asked, and every source dropped what it held. Tell
    /// the CLI through `app-status.json`.
    private func buffersDiscarded(at request: Date) {
        logger.log("delete request: dropped buffered audio, video and screen text state")
        statusWriter.buffersDiscardedAt = request
        statusWriter.write(controller.state)
        refreshSourceLines()
    }
}
