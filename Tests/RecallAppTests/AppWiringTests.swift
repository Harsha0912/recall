import RecallKit
import Testing

@testable import RecallApp

@Test func requestingPermissionsOpensThePaneOfTheFirstOneMissing() async {
    #expect(await PermissionRequester.paneToOpen(stillMissing: []) == nil)
    let pane = await PermissionRequester.paneToOpen(stillMissing: [.screenRecording, .microphone])
    #expect(pane == .screenRecording)
}

@MainActor
@Test func diskReadsJoinPendingWorkAndWaitAMinuteBeforeSamplingAgain() async throws {
    let sampler = DiskSpaceCheck()
    let now = ContinuousClock.now
    var reads = 0
    let first = try #require(sampler.runIfDue(now: now) { reads += 1 })
    let concurrent = sampler.runIfDue(now: now + .seconds(5)) { reads += 1 }
    #expect(concurrent == first)
    await concurrent?.value
    #expect(reads == 1)
    #expect(sampler.runIfDue(now: now + .seconds(59)) { reads += 1 } == nil)
    await sampler.runIfDue(now: now + .seconds(60)) { reads += 1 }?.value
    #expect(reads == 2)
}
