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
        else {
            noteForNextStart(now: now)
            return .appNotRunning
        }

        let request = try ask(now: now)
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

    private func ask(now: Date) throws -> Date? {
        try RecordingControl(dataDirectory: dataDirectory).update { state in
            state.discardBuffersRequestedAt = Self.requestTime(
                now: now,
                previous: state.discardBuffersRequestedAt
            )
        }.discardBuffersRequestedAt
    }

    private func noteForNextStart(now: Date) {
        let control = RecordingControl(dataDirectory: dataDirectory)
        guard FileManager.default.fileExists(atPath: control.fileURL.path) else { return }
        _ = try? ask(now: now)
    }

    static func requestTime(now: Date, previous: Date?) -> Date {
        let rounded = Date(timeIntervalSince1970: now.timeIntervalSince1970.rounded(.down))
        guard let previous, previous >= rounded else { return rounded }
        return previous.addingTimeInterval(1)
    }
}
