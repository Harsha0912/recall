public protocol CaptureSource: AnyObject, Sendable {
    var name: String { get }

    func start() async throws

    func stop() async

    func apply(_ state: RecordingState) async

    func statusLine() async -> String

    func discardBuffered() async
}

extension CaptureSource {
    public func discardBuffered() async {}
}
