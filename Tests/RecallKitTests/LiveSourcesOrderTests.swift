import Foundation
import RecallCore
import RecallKit
import Testing

/// A source that holds up its first "recording" switch until the test lets
/// it go, like a microphone that takes a second to start.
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

/// A source that remembers the last switches it was handed.
private actor LastStateSource: CaptureSource {
    nonisolated let name = "Last"
    private(set) var last: RecordingState?

    func start() async throws {}
    func stop() async {}
    func statusLine() async -> String { "fine" }
    func apply(_ state: RecordingState) async { last = state }
}

/// A resume and then a pause, while a slow source is still starting from the
/// resume: the pause must be what every source ends up with.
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
    for _ in 0..<100 where await !slow.isHoldingResume {
        try await Task.sleep(for: .milliseconds(20))
    }
    #expect(await slow.isHoldingResume)
    try control.update { $0.paused = true }
    // Long enough for the control file check (every 0.5 s) to see the pause.
    try await Task.sleep(for: .milliseconds(1_500))
    await slow.letGo()
    for _ in 0..<100 where await last.last?.paused != true {
        try await Task.sleep(for: .milliseconds(20))
    }
    try await Task.sleep(for: .milliseconds(300))

    #expect(try control.read().paused)
    #expect(await last.last?.paused == true)
    await live.stop()
}
