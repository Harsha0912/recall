import Foundation
import RecallCore
import RecallProcessTestSupport
import Testing

@testable import RecallKit

private final class Latch: @unchecked Sendable {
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

private actor SavingSource: CaptureSource {
    nonisolated let name = "Saving"
    private(set) var calls: [String] = []
    private let discardGate: Latch?
    private let saveGate: Latch?

    init(discardGate: Latch? = nil, saveGate: Latch? = nil) {
        self.discardGate = discardGate
        self.saveGate = saveGate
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
        calls.append("save")
        let gate = saveGate
        return Task { await gate?.wait() }
    }
}

private let ranges = [
    Date(timeIntervalSince1970: 1_800_000_000)...Date(timeIntervalSince1970: 1_800_000_600)
]

private func started(_ source: SavingSource) async throws -> (LiveSources, URL) {
    let folder = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
    let control = RecordingControl(dataDirectory: folder)
    try control.write(RecordingState())
    let live = LiveSources(sources: [source])
    await live.start(control: control)
    return (live, folder)
}

@Test func anEarlySaveWaitsBehindADiscardThatWasAskedFirst() async throws {
    let discardGate = Latch()
    let source = SavingSource(discardGate: discardGate)
    let (live, folder) = try await started(source)
    defer { try? FileManager.default.removeItem(at: folder) }

    let discard = Task { await live.discardBuffered() }
    try await waitUntil { await source.calls == ["discard started"] }
    let save = Task { await live.saveBuffered(capturedIn: ranges) }
    try await Task.sleep(for: .milliseconds(100))
    #expect(await source.calls == ["discard started"])

    discardGate.open()
    await discard.value
    await save.value
    #expect(await source.calls == ["discard started", "discard finished", "save"])
    await live.stop()
}

@Test func aSettlingEarlySaveDoesNotHoldUpADiscard() async throws {
    let saveGate = Latch()
    let source = SavingSource(saveGate: saveGate)
    let (live, folder) = try await started(source)
    defer { try? FileManager.default.removeItem(at: folder) }

    let save = Task { await live.saveBuffered(capturedIn: ranges) }
    try await waitUntil { await source.calls == ["save"] }
    await live.discardBuffered()
    #expect(await source.calls == ["save", "discard started", "discard finished"])

    saveGate.open()
    await save.value
    await live.stop()
}

@Test func anEarlySaveNobodyWantsAnyMoreIsNotStarted() async throws {
    let source = SavingSource()
    let (live, folder) = try await started(source)
    defer { try? FileManager.default.removeItem(at: folder) }

    await live.saveBuffered(capturedIn: ranges, isWanted: { false })
    #expect(await source.calls.isEmpty)

    await live.stop()
    await live.saveBuffered(capturedIn: ranges)
    #expect(await source.calls.isEmpty)
}

@Test func aPauseOrDiscardWrittenJustBeforeTheRequestWinsBeforeItIsApplied() async throws {
    let paused = SavingSource()
    let (pausedLive, pausedFolder) = try await started(paused)
    defer { try? FileManager.default.removeItem(at: pausedFolder) }
    try RecordingControl(dataDirectory: pausedFolder).write(RecordingState(paused: true))
    await pausedLive.saveBuffered(capturedIn: ranges)
    #expect(await !paused.calls.contains("save"))
    await pausedLive.stop()

    let discarding = SavingSource()
    let (discardingLive, discardingFolder) = try await started(discarding)
    defer { try? FileManager.default.removeItem(at: discardingFolder) }
    try RecordingControl(dataDirectory: discardingFolder).write(
        RecordingState(discardBuffersRequestedAt: Date(timeIntervalSince1970: 1_800_000_700))
    )
    await discardingLive.saveBuffered(capturedIn: ranges)
    #expect(await !discarding.calls.contains("save"))
    await discardingLive.stop()
}
