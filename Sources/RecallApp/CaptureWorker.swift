import RecallCore
import RecallKit

/// Runs the capture pipeline away from the main thread.
///
/// Reading another app's accessibility tree can take a few hundred
/// milliseconds. Doing it on the main thread would freeze the menu bar icon
/// for that long every few seconds. An actor runs one capture at a time on a
/// background thread, and the pipeline never leaves it.
actor CaptureWorker {
    /// What one tick did, plus the new total, so the menu can show both.
    struct Report: Sendable {
        var outcome: CaptureOutcome
        var momentCount: Int
    }

    private let config: RecallConfig
    private var pipeline: CapturePipeline?

    init(config: RecallConfig) {
        self.config = config
    }

    func captureOnce() throws -> Report {
        let pipeline = try openPipeline()
        let outcome = try pipeline.captureOnce()
        return Report(outcome: outcome, momentCount: try pipeline.store.count())
    }

    func momentCount() throws -> Int {
        try openPipeline().store.count()
    }

    /// Opens the database on first use instead of at launch. Opening reads
    /// the key from the Keychain, and that should happen here, off the main
    /// thread, too.
    private func openPipeline() throws -> CapturePipeline {
        if let pipeline {
            return pipeline
        }
        let opened = try CapturePipeline.live(config: config)
        pipeline = opened
        return opened
    }
}
