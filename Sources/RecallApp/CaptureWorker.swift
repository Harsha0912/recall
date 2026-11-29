import Foundation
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

    /// What the app needs to know once the database is open.
    struct Opened: Sendable {
        var momentCount: Int
        var captureInterval: TimeInterval
    }

    enum WorkerError: Error, CustomStringConvertible {
        case notOpen

        var description: String { "The database is not open." }
    }

    private let dataDirectory: URL
    private var pipeline: CapturePipeline?
    /// Counted once at open, then raised by one for each saved moment, so a
    /// tick does not run `SELECT count(*)` every two seconds.
    private var momentCount = 0

    init(dataDirectory: URL) {
        self.dataDirectory = dataDirectory
    }

    /// Reads `config.json`, opens the database and counts its moments.
    ///
    /// Opening reads the key from the Keychain, which can show a password
    /// prompt. The app calls this once at launch and again only when the user
    /// picks Retry, never on every tick.
    func open() throws -> Opened {
        let config = try ConfigFile.load(dataDirectory: dataDirectory)
        let opened = try CapturePipeline.live(config: config)
        momentCount = try opened.momentCount()
        pipeline = opened
        return Opened(momentCount: momentCount, captureInterval: config.captureInterval)
    }

    func captureOnce() throws -> Report {
        guard let pipeline else {
            throw WorkerError.notOpen
        }
        let outcome = try pipeline.captureOnce()
        if case .saved = outcome {
            momentCount += 1
        }
        return Report(outcome: outcome, momentCount: momentCount)
    }
}
