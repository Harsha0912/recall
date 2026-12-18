import Foundation

public protocol CaptureSource: StatusSource {
    func start() async throws

    func stop() async

    func apply(_ state: RecordingState) async

    func discardBuffered() async

    func saveBuffered(capturedIn ranges: [ClosedRange<Date>]) async -> Task<Void, Never>?
}

extension CaptureSource {
    public func discardBuffered() async {}

    public func saveBuffered(capturedIn ranges: [ClosedRange<Date>]) async -> Task<Void, Never>? {
        nil
    }
}
