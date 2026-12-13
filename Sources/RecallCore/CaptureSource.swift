public protocol CaptureSource: StatusSource {
    func start() async throws

    func stop() async

    func apply(_ state: RecordingState) async

    func discardBuffered() async
}

extension CaptureSource {
    public func discardBuffered() async {}
}
