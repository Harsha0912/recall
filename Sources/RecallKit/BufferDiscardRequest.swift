import Foundation

/// Asks a running Recall.app to drop the audio and video it holds in memory,
/// before `recall delete` removes what is saved.
///
/// `recall delete` runs in a different process from the app, so it cannot
/// call the recorders. It writes the request into `control.json`, which the
/// app checks twice a second, and waits for the app to confirm in
/// `app-status.json`. Dropping first and deleting second means nothing the
/// app saves in between can survive the delete.
public struct BufferDiscardRequest: Sendable {
    public enum Outcome: Equatable, Sendable {
        /// The app dropped what it held.
        case confirmed
        /// No app runs with this data folder, so nothing is in memory.
        case appNotRunning
        /// The app runs but did not answer in time.
        case noAnswer
    }

    public let dataDirectory: URL

    public init(dataDirectory: URL) {
        self.dataDirectory = dataDirectory
    }

    /// Sends the request and waits up to `timeout` seconds for the answer.
    public func send(
        now: Date = Date(),
        timeout: TimeInterval = 3,
        isRunning: (Int32) -> Bool = AppStatus.processIsRunning
    ) throws -> Outcome {
        guard let status = try? AppStatusFile.read(in: dataDirectory),
            !status.isStale(now: now, isRunning: isRunning)
        else { return .appNotRunning }

        let control = RecordingControl(dataDirectory: dataDirectory)
        let request = try control.update { state in
            state.discardBuffersRequestedAt = Self.requestTime(
                now: now,
                previous: state.discardBuffersRequestedAt
            )
        }.discardBuffersRequestedAt
        guard let request else { return .noAnswer }

        let deadline = Date().addingTimeInterval(timeout)
        while Date() < deadline {
            if let done = (try? AppStatusFile.read(in: dataDirectory))?.buffersDiscardedAt,
                done >= request
            {
                return .confirmed
            }
            Thread.sleep(forTimeInterval: 0.1)
        }
        return .noAnswer
    }

    /// Whole seconds, because `app-status.json` keeps whole seconds, and
    /// always later than the last request, so the app sees a change.
    static func requestTime(now: Date, previous: Date?) -> Date {
        let rounded = Date(timeIntervalSince1970: now.timeIntervalSince1970.rounded(.down))
        guard let previous, previous >= rounded else { return rounded }
        return previous.addingTimeInterval(1)
    }
}
