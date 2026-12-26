import Foundation
import RecallCore
import RecallKit
import Testing

private let asked = Date(timeIntervalSinceReferenceDate: 800_000_000)

private actor SavesLater: CaptureSource {
    nonisolated let name = "Saves later"

    func start() async throws {}
    func stop() async {}
    func apply(_ state: RecordingState) async {}
    func statusLine() async -> String { "fine" }

    func askToSaveBuffered(capturedIn ranges: [ClosedRange<Date>]) async -> EarlySaveAnswer {
        EarlySaveAnswer(save: nil, retry: EarlySaveRetry(at: asked + 10, ranges: ranges))
    }
}

@Test func theAwayWrappersPassOnWhenToAskForAnEarlySaveAgain() async {
    let ranges = [(asked - 30)...asked]
    let expected = EarlySaveRetry(at: asked + 10, ranges: ranges)
    let wrappers: [any CaptureSource] = [
        AwayAwareSource(wrapping: SavesLater(), gate: AwayGate()),
        AwayStoppingSource(wrapping: SavesLater(), gate: AwayGate()),
    ]
    for wrapper in wrappers {
        #expect(await wrapper.askToSaveBuffered(capturedIn: ranges).retry == expected)
    }
}
