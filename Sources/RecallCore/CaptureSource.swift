import Foundation

public protocol CaptureSource: StatusSource {
    func start() async throws

    func stop() async

    func apply(_ state: RecordingState) async

    func apply(_ state: RecordingState, order: Int) async

    func discardBuffered() async

    func saveBuffered(capturedIn ranges: [ClosedRange<Date>]) async -> Task<Void, Never>?

    func saveSpeechAtNextPause(heardBy cutoff: Date) async -> Bool

    func askToSaveBuffered(capturedIn ranges: [ClosedRange<Date>]) async -> EarlySaveAnswer

    func mayStartAgain(_ state: RecordingState) async -> Bool
}

public struct NewestChange: Sendable {
    private var newest = Int.min

    public init() {}

    public mutating func allows(_ state: RecordingState, order: Int) -> Bool {
        let isCurrent = order >= newest
        newest = max(newest, order)
        return isCurrent || state.paused
    }
}

public struct EarlySaveRetry: Equatable, Sendable {
    public var at: Date
    public var ranges: [ClosedRange<Date>]

    public init(at: Date, ranges: [ClosedRange<Date>]) {
        self.at = at
        self.ranges = ranges
    }
}

public struct EarlySaveAnswer: Sendable {
    public var save: Task<Void, Never>?
    public var retry: EarlySaveRetry?

    public init(save: Task<Void, Never>?, retry: EarlySaveRetry? = nil) {
        self.save = save
        self.retry = retry
    }
}

extension CaptureSource {
    public func apply(_ state: RecordingState, order: Int) async {
        await apply(state)
    }

    public func discardBuffered() async {}

    public func saveBuffered(capturedIn ranges: [ClosedRange<Date>]) async -> Task<Void, Never>? {
        nil
    }

    public func saveSpeechAtNextPause(heardBy cutoff: Date) async -> Bool {
        false
    }

    public func askToSaveBuffered(capturedIn ranges: [ClosedRange<Date>]) async -> EarlySaveAnswer {
        EarlySaveAnswer(save: await saveBuffered(capturedIn: ranges))
    }

    public func mayStartAgain(_ state: RecordingState) async -> Bool {
        !state.isStopped
    }
}
