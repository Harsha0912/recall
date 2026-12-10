import Foundation

public struct BufferDiscardRequest: Sendable {
    public enum Outcome: Equatable, Sendable {
        case confirmed
        case appNotRunning
        case noAnswer
    }

    public let dataDirectory: URL

    public init(dataDirectory: URL) {
        self.dataDirectory = dataDirectory
    }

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

    static func requestTime(now: Date, previous: Date?) -> Date {
        let rounded = Date(timeIntervalSince1970: now.timeIntervalSince1970.rounded(.down))
        guard let previous, previous >= rounded else { return rounded }
        return previous.addingTimeInterval(1)
    }
}
