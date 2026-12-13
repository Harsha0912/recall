import Foundation
import RecallCore
import Testing

@testable import RecallKit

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
    private(set) var states: [RecordingState] = []
    var last: RecordingState? { states.last }

    func start() async throws {}
    func stop() async {}
    func statusLine() async -> String { "fine" }
    func apply(_ state: RecordingState) async { states.append(state) }
}

@Test func aFailedRereadPausesUntilTheUnchangedControlCanBeReadAgain() async throws {
    let folder = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
    defer { try? FileManager.default.removeItem(at: folder) }
    let control = RecordingControl(dataDirectory: folder)
    try control.write(RecordingState())
    let source = LastStateSource()
    let live = LiveSources(sources: [source])
    await live.start(control: control)
    #expect(await source.last?.recordsScreen == true)

    try FileManager.default.setAttributes(
        [.posixPermissions: 0],
        ofItemAtPath: control.fileURL.path
    )
    await live.follow(control)
    try FileManager.default.setAttributes(
        [.posixPermissions: 0o600],
        ofItemAtPath: control.fileURL.path
    )
    #expect(await source.states.contains(.unreadable))
    try await waitFor(within: 3) { await source.last?.recordsScreen == true }
    #expect(await source.last?.recordsScreen == true)
    await live.stop()
}

@Test func aBriefResumeDuringRereadCannotHideTheNextPause() async throws {
    let folder = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
    defer { try? FileManager.default.removeItem(at: folder) }
    let control = RecordingControl(dataDirectory: folder)
    let paused = RecordingState(paused: true)
    try control.write(paused)
    let source = LastStateSource()
    let live = LiveSources(sources: [source])
    await live.start(control: control)

    try control.write(RecordingState())
    await live.follow(control)
    try control.write(paused)
    try await waitFor(within: 3) { await source.last == paused }
    #expect(await source.states.contains(RecordingState()))
    #expect(await source.last == paused)
    await live.stop()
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
    try await waitFor {
        let states = await last.states
        return states.contains { !$0.paused } && states.last?.paused == true
    }
    await live.stop()

    let states = await last.states
    #expect(try control.read().paused)
    #expect(states.contains { !$0.paused })
    #expect(states.last?.paused == true)
}
