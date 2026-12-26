import Foundation
import RecallCore
import RecallStorage
import Testing

@testable import RecallScreen

private actor PauseHeldSource: FrameSource {
    private(set) var stopping = false
    private var released = false
    private var waiting: CheckedContinuation<Void, Never>?

    func start(
        settings: FrameSourceSettings,
        onFrame: @escaping @Sendable (ScreenFrame) -> Void,
        onStop: @escaping @Sendable (String) -> Void
    ) async throws {}

    func stop() async {
        stopping = true
        guard !released else { return }
        await withCheckedContinuation { waiting = $0 }
    }

    func release() {
        released = true
        waiting?.resume()
        waiting = nil
    }
}

@Test(.timeLimit(.minutes(10)))
func aStopWhileAPauseIsSettlingLeavesNoPauseNote() async throws {
    let test = try VisualTestFolder()
    defer { try? FileManager.default.removeItem(at: test.folder) }
    let source = PauseHeldSource()
    let coverage = CaptureCoverage()
    let recorder = FrameRecorder(
        context: test.context,
        source: source,
        frontWindow: FakeFrontWindow(),
        segmentDuration: 300,
        now: { moment(100) },
        makeEncoder: makeHEVCEncoder,
        liveCoverage: coverage,
        videoSpace: VideoSpace(interval: .seconds(600), available: { _ in 100_000_000_000 })
    )
    var state = RecordingState()
    state.visualTrial = VisualTrial(steadySampling: true)
    await recorder.apply(state)
    try await recorder.start()
    try #require(await recorder.capturing)

    var paused = state
    paused.paused = true
    let change = paused
    let pausing = Task { await recorder.apply(change) }
    while await !source.stopping { try await Task.sleep(for: .milliseconds(5)) }
    let stopping = Task { await recorder.stop() }
    while await recorder.started { try await Task.sleep(for: .milliseconds(5)) }
    await source.release()
    await pausing.value
    await stopping.value

    #expect(coverage.explanation(at: moment(101)) == nil)
}
