import Foundation
import RecallCore
import RecallKit
import Testing

private actor SlowToResumeSource: CaptureSource {
    nonisolated let name = "Slow"
    private var isHolding = false
    private var held: CheckedContinuation<Void, Never>?

    func start() async throws {}
    func stop() async {}
    func statusLine() async -> String { "fine" }

    func apply(_ state: RecordingState) async {
        guard !state.paused, !isHolding else { return }
        isHolding = true
        await withCheckedContinuation { held = $0 }
    }

    var isHoldingResume: Bool { held != nil }

    func letGo() {
        held?.resume()
        held = nil
    }
}

private actor LastStateSource: CaptureSource {
    nonisolated let name = "Last"
    private(set) var last: RecordingState?

    func start() async throws {}
    func stop() async {}
    func statusLine() async -> String { "fine" }
    func apply(_ state: RecordingState) async { last = state }
}

@Test func aPauseAfterAResumeIsNeverOverwrittenByTheResume() async throws {
    let folder = FileManager.default.temporaryDirectory
        .appendingPathComponent("recall-order-tests-\(UUID().uuidString)")
    defer { try? FileManager.default.removeItem(at: folder) }
    let control = RecordingControl(dataDirectory: folder)
    try control.update { $0.paused = true }
    let slow = SlowToResumeSource()
    let last = LastStateSource()
    let live = LiveSources(sources: [slow, last])
    await live.start(control: control)

    try control.update { $0.paused = false }
    try await waitFor { await slow.isHoldingResume }
    #expect(await slow.isHoldingResume)
    try control.update { $0.paused = true }
    try await Task.sleep(for: .milliseconds(1_500))
    await slow.letGo()
    try await waitFor { await last.last?.paused == true }
    try await Task.sleep(for: .milliseconds(300))

    #expect(try control.read().paused)
    #expect(await last.last?.paused == true)
    await live.stop()
}

@Test func driveSignInHoldsCaptureAcrossStartupAndControlChanges() async throws {
    let folder = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
    defer { try? FileManager.default.removeItem(at: folder) }
    let control = RecordingControl(dataDirectory: folder)
    try control.write(RecordingState())
    let first = LastStateSource()
    let last = LastStateSource()
    let live = LiveSources(sources: [first, last])

    await live.setDriveSignInPaused(true, control: control)
    await live.start(control: control)
    #expect(await first.last?.recordsScreen == false)
    #expect(await last.last?.isStopped == true)
    #expect(try !control.read().paused)
    await live.apply(RecordingState())
    #expect(await last.last?.recordsScreenPixels == false)

    try control.update { $0.callMode = true }
    try await waitFor(within: 3) { await last.last?.callMode == true }
    #expect(await last.last?.callMode == true)
    #expect(await first.last?.recordsSystemAudio == false)
    #expect(await last.last?.isStopped == true)

    await live.setDriveSignInPaused(false, control: control)
    #expect(await first.last?.recordsScreen == true)
    #expect(await last.last?.recordsSystemAudio == true)
    await live.stop()
}

@Test func driveSignInRespectsLocksAndUserPausesWhenItEnds() async throws {
    let folder = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
    defer { try? FileManager.default.removeItem(at: folder) }
    let control = RecordingControl(dataDirectory: folder)
    let gate = AwayGate()
    let source = LastStateSource()
    let live = LiveSources(sources: [AwayAwareSource(wrapping: source, gate: gate)])
    await live.start(control: control)
    #expect(await source.last?.recordsScreen == true)
    await live.setDriveSignInPaused(true, control: control)
    #expect(await source.last?.isStopped == true)
    gate.set(.screenLocked, active: true)
    await live.setDriveSignInPaused(false, control: control)
    #expect(await source.last?.isStopped == true)
    gate.set(.screenLocked, active: false)
    await live.apply(control.currentOrPaused())
    #expect(await source.last?.recordsScreen == true)

    await live.setDriveSignInPaused(true, control: control)
    try control.update { $0.paused = true }
    await live.setDriveSignInPaused(false, control: control)
    #expect(await source.last?.isStopped == true)
    #expect(try control.read().paused)
    await live.stop()
}
