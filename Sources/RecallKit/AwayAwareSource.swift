import RecallCore

/// Wraps a recorder so it also pauses while `AwayGate` says nobody is at
/// the Mac. Everything else passes straight through.
///
/// The app wraps screen text, audio and the visual record, not the local
/// server. When the lock state changes, the app calls `LiveSources.apply`
/// with the saved switches, and each wrapper hands its recorder the
/// adjusted copy. `LiveSources` and the recorders need no lock code at all.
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

    public func discardBuffered() async {
        await wrapped.discardBuffered()
    }
}
