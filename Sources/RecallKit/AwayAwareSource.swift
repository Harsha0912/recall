import RecallCore

public actor AwayAwareSource: CaptureSource {
    public nonisolated let name: String
    private let wrapped: any CaptureSource
    private let gate: AwayGate

    public init(wrapping source: any CaptureSource, gate: AwayGate) {
        self.name = source.name
        self.wrapped = source
        self.gate = gate
    }

    public func start() async throws {
        try await wrapped.start()
    }

    public func stop() async {
        await wrapped.stop()
    }

    public func apply(_ state: RecordingState) async {
        await wrapped.apply(gate.adjusted(state))
    }

    public func statusLine() async -> String {
        await wrapped.statusLine()
    }

    public func statusDetails() async -> [String] {
        await wrapped.statusDetails()
    }

    public func discardBuffered() async {
        await wrapped.discardBuffered()
    }
}
