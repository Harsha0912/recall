import Foundation
import RecallCore

public actor AwayAwareSource: CaptureSource {
    public nonisolated let name: String
    private let wrapped: any CaptureSource
    private let gate: AwayGate
    private var requested: RecordingState?
    private var requestedOrder: Int?
    private var sent: RecordingState?
    private var newest = NewestChange()

    public init(wrapping source: any CaptureSource, gate: AwayGate) {
        self.name = source.name
        self.wrapped = source
        self.gate = gate
    }

    public func start() async throws {
        try await wrapped.start()
        guard let requested else { return }
        let current = gate.adjusted(requested)
        if current != sent {
            await send(current, order: requestedOrder)
        }
    }

    public func stop() async {
        await wrapped.stop()
    }

    public func apply(_ state: RecordingState) async {
        await request(state, order: nil)
    }

    public func apply(_ state: RecordingState, order: Int) async {
        guard newest.allows(state, order: order) else { return }
        await request(state, order: order)
    }

    private func request(_ state: RecordingState, order: Int?) async {
        requested = state
        requestedOrder = order
        await send(gate.adjusted(state), order: order)
    }

    private func send(_ state: RecordingState, order: Int?) async {
        sent = state
        if let order {
            await wrapped.apply(state, order: order)
        } else {
            await wrapped.apply(state)
        }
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

    public func saveBuffered(capturedIn ranges: [ClosedRange<Date>]) async -> Task<Void, Never>? {
        await wrapped.saveBuffered(capturedIn: ranges)
    }

    public func saveSpeechAtNextPause(heardBy cutoff: Date) async -> Bool {
        guard !gate.stopsAudio else { return false }
        return await wrapped.saveSpeechAtNextPause(heardBy: cutoff)
    }

    public func askToSaveBuffered(capturedIn ranges: [ClosedRange<Date>]) async -> EarlySaveAnswer {
        await wrapped.askToSaveBuffered(capturedIn: ranges)
    }

    public func mayStartAgain(_ state: RecordingState) async -> Bool {
        guard gate.audioEpoch != nil else { return false }
        return await wrapped.mayStartAgain(gate.adjusted(state))
    }
}
