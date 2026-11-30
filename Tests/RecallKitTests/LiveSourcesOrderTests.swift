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
