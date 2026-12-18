import Foundation
import RecallCore

public actor AwayStoppingSource: CaptureSource {
    public nonisolated let name: String
    private let wrapped: any CaptureSource
    private let gate: AwayGate
    private var wanted = false
    private var running = false

    public init(wrapping source: any CaptureSource, gate: AwayGate) {
        self.name = source.name
        self.wrapped = source
        self.gate = gate
    }

    public func start() async throws {
        wanted = true
        try await follow()
    }

    public func stop() async {
        wanted = false
        try? await follow()
    }

    public func apply(_ state: RecordingState) async {
        await wrapped.apply(gate.adjusted(state))
        try? await follow()
    }

    public func statusLine() async -> String {
        if wanted, !running, gate.stopsAudio {
            return "stopped while away, model memory released"
        }
        return await wrapped.statusLine()
    }

    public func statusDetails() async -> [String] {
        running ? await wrapped.statusDetails() : []
    }

    public func discardBuffered() async {
        await wrapped.discardBuffered()
    }

    public func saveBuffered(capturedIn ranges: [ClosedRange<Date>]) async -> Task<Void, Never>? {
        await wrapped.saveBuffered(capturedIn: ranges)
    }

    public func saveSpeechAtNextPause(heardBy cutoff: Date) async -> Bool {
        guard running, !gate.audioCheck() else { return false }
        return await wrapped.saveSpeechAtNextPause(heardBy: cutoff)
    }

    public func askToSaveBuffered(capturedIn ranges: [ClosedRange<Date>]) async -> EarlySaveAnswer {
        await wrapped.askToSaveBuffered(capturedIn: ranges)
    }

    private func follow() async throws {
        let shouldRun = wanted && !gate.stopsAudio
        if shouldRun, !running {
            running = true
            do {
                try await wrapped.start()
            } catch {
                running = false
                throw error
            }
        } else if !shouldRun, running {
            running = false
            await wrapped.stop()
        }
    }
}
