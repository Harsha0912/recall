import Foundation
import Testing

@testable import RecallScreen

@Test func aCaptureThatStopsRightAwayIsNotCalledHealthy() {
    let start = ContinuousClock.now
    func isHealthy(after seconds: Int) -> Bool {
        RestartTiming(clock: { start + .seconds(seconds) }).ranHealthy(since: start)
    }

    #expect(!isHealthy(after: 0))
    #expect(!isHealthy(after: 5))
    #expect(isHealthy(after: 60))
}

@Test func waitingPicturesAreLimitedInMemoryUnlessSomeoneChoosesALimit() {
    let inbox = FrameInbox(capacity: 4)

    let limit = Mirror(reflecting: inbox).children.first { $0.label == "maxBytes" }?.value as? Int

    #expect(limit == FrameInbox.maxWaitingBytes)
    #expect(FrameInbox.maxWaitingBytes <= 1_024 * 1_024 * 1_024)
}
