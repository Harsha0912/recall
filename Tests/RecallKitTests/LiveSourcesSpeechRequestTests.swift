import Foundation
import RecallCore
import Testing

@testable import RecallKit

private final class Gate: @unchecked Sendable {
    private let lock = NSLock()
    private var isOpen = false
    private var waiting: [CheckedContinuation<Void, Never>] = []

    func wait() async {
        await withCheckedContinuation { continuation in
            let open = lock.withLock { () -> Bool in
                if isOpen { return true }
                waiting.append(continuation)
                return false
            }
            if open { continuation.resume() }
        }
    }

    func open() {
        let held = lock.withLock { () -> [CheckedContinuation<Void, Never>] in
            isOpen = true
            defer { waiting = [] }
            return waiting
        }
        for continuation in held {
            continuation.resume()
        }
    }
}

private actor ListeningSource: CaptureSource {
    nonisolated let name: String
    private(set) var calls: [String] = []
    private(set) var cutoffs: [Date] = []
    private let holdsSpeech: Bool
    private let discardGate: Gate?

    init(name: String = "Listening", holdsSpeech: Bool = true, discardGate: Gate? = nil) {
        self.name = name
        self.holdsSpeech = holdsSpeech
        self.discardGate = discardGate
    }

    func start() async throws {}
    func stop() async {}
    func statusLine() async -> String { "fine" }
    func apply(_ state: RecordingState) async {}

    func discardBuffered() async {
        calls.append("discard started")
        await discardGate?.wait()
        calls.append("discard finished")
    }

    func saveBuffered(capturedIn ranges: [ClosedRange<Date>]) async -> Task<Void, Never>? {
        calls.append("screen")
        return nil
    }

    func saveSpeechAtNextPause(heardBy cutoff: Date) async -> Bool {
        calls.append("speech")
        cutoffs.append(cutoff)
        return holdsSpeech
    }
}

private let opened = Date(timeIntervalSince1970: 1_800_000_000)

private func started(_ sources: [ListeningSource]) async throws -> (LiveSources, URL) {
    let folder = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
    let control = RecordingControl(dataDirectory: folder)
    try control.write(RecordingState())
    let live = LiveSources(sources: sources)
    await live.start(control: control)
    return (live, folder)
}

@Test func aSpeechRequestReachesEverySourceOnceWithItsCutoff() async throws {
    let quiet = ListeningSource(name: "Quiet", holdsSpeech: false)
    let speaking = ListeningSource(name: "Speaking")
    let (live, folder) = try await started([quiet, speaking])
    defer { try? FileManager.default.removeItem(at: folder) }

    #expect(await live.saveSpeechAtNextPause(heardBy: opened))

    #expect(await quiet.calls == ["speech"])
    #expect(await speaking.calls == ["speech"])
    #expect(await quiet.cutoffs + speaking.cutoffs == [opened, opened])
    await live.stop()
}

@Test func aSpeechRequestNoSourceTakesIsReportedAsNotTaken() async throws {
    let quiet = ListeningSource(holdsSpeech: false)
    let (live, folder) = try await started([quiet])
    defer { try? FileManager.default.removeItem(at: folder) }

    #expect(await live.saveSpeechAtNextPause(heardBy: opened) == false)
    #expect(await quiet.calls == ["speech"])
    await live.stop()
}

@Test func speechAndScreenRequestsStayApart() async throws {
    let source = ListeningSource()
    let (live, folder) = try await started([source])
    defer { try? FileManager.default.removeItem(at: folder) }

    await live.saveSpeechAtNextPause(heardBy: opened)
    #expect(await source.calls == ["speech"])

    for _ in 0..<3 {
        await live.saveBuffered(capturedIn: [opened...opened.addingTimeInterval(600)])
    }
    #expect(await source.calls == ["speech", "screen", "screen", "screen"])
    await live.stop()
}

@Test func aSpeechRequestNobodyWantsAnyMoreIsNotPassedOn() async throws {
    let source = ListeningSource()
    let (live, folder) = try await started([source])
    defer { try? FileManager.default.removeItem(at: folder) }

    #expect(await live.saveSpeechAtNextPause(heardBy: opened, isWanted: { false }) == false)
    #expect(await source.calls.isEmpty)

    await live.stop()
    #expect(await live.saveSpeechAtNextPause(heardBy: opened) == false)
    #expect(await source.calls.isEmpty)
}

@Test func aPauseOrDiscardWrittenJustBeforeASpeechRequestWins() async throws {
    let paused = ListeningSource()
    let (pausedLive, pausedFolder) = try await started([paused])
    defer { try? FileManager.default.removeItem(at: pausedFolder) }
    try RecordingControl(dataDirectory: pausedFolder).write(RecordingState(paused: true))
    #expect(await pausedLive.saveSpeechAtNextPause(heardBy: opened) == false)
    #expect(await !paused.calls.contains("speech"))
    await pausedLive.stop()

    let discarding = ListeningSource()
    let (discardingLive, discardingFolder) = try await started([discarding])
    defer { try? FileManager.default.removeItem(at: discardingFolder) }
    try RecordingControl(dataDirectory: discardingFolder).write(
        RecordingState(discardBuffersRequestedAt: Date(timeIntervalSince1970: 1_800_000_700))
    )
    #expect(await discardingLive.saveSpeechAtNextPause(heardBy: opened) == false)
    #expect(await !discarding.calls.contains("speech"))
    await discardingLive.stop()
}

@Test func aSpeechRequestWaitsBehindADiscardThatWasAskedFirst() async throws {
    let discardGate = Gate()
    let source = ListeningSource(discardGate: discardGate)
    let (live, folder) = try await started([source])
    defer { try? FileManager.default.removeItem(at: folder) }

    let discard = Task { await live.discardBuffered() }
    try await waitFor(within: 10) { await source.calls == ["discard started"] }
    let request = Task { await live.saveSpeechAtNextPause(heardBy: opened) }
    try await Task.sleep(for: .milliseconds(100))
    #expect(await source.calls == ["discard started"])

    discardGate.open()
    await discard.value
    #expect(await request.value)
    #expect(await source.calls == ["discard started", "discard finished", "speech"])
    await live.stop()
}

@Test func aDiskHoldBlocksReplaySpeechRequestsBeforeTheNextRecorderUpdate() async throws {
    let gate = AwayGate()
    let inner = ListeningSource()
    let aware = AwayAwareSource(wrapping: inner, gate: gate)
    let stopping = AwayStoppingSource(wrapping: inner, gate: gate)
    try await stopping.start()

    gate.setDiskSpace(.nearlyFull)
    #expect(await aware.saveSpeechAtNextPause(heardBy: opened) == false)
    #expect(await stopping.saveSpeechAtNextPause(heardBy: opened) == false)
    #expect(await inner.calls.isEmpty)

    gate.setDiskSpace(.low)
    #expect(await aware.saveSpeechAtNextPause(heardBy: opened))
    #expect(await stopping.saveSpeechAtNextPause(heardBy: opened))
    #expect(await inner.calls == ["speech", "speech"])
    await stopping.stop()
}

@Test func theAwayWrappersPassASpeechRequestOnOnlyWhileAudioRuns() async throws {
    let gate = AwayGate()
    let inner = ListeningSource()
    let aware = AwayAwareSource(wrapping: inner, gate: gate)
    let stopping = AwayStoppingSource(wrapping: inner, gate: gate)

    #expect(await stopping.saveSpeechAtNextPause(heardBy: opened) == false)
    try await stopping.start()
    #expect(await stopping.saveSpeechAtNextPause(heardBy: opened))
    #expect(await aware.saveSpeechAtNextPause(heardBy: opened))
    #expect(await inner.calls == ["speech", "speech"])

    gate.set(.screenLocked, active: true)
    #expect(await aware.saveSpeechAtNextPause(heardBy: opened) == false)
    #expect(await stopping.saveSpeechAtNextPause(heardBy: opened) == false)
    #expect(await inner.calls == ["speech", "speech"])
}
