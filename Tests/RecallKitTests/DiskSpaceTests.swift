import RecallCore
import RecallKit
import Testing

private let gigabyte: Int64 = 1_000_000_000

@Test func diskSpaceStepsDownAtFiveAndOneGigabytes() {
    #expect(DiskSpace.enough.next(freeBytes: 5 * gigabyte) == .enough)
    #expect(DiskSpace.enough.next(freeBytes: 5 * gigabyte - 1) == .low)
    #expect(DiskSpace.enough.next(freeBytes: gigabyte - 1) == .nearlyFull)
    #expect(DiskSpace.low.next(freeBytes: gigabyte - 1) == .nearlyFull)
}

@Test func diskSpaceRecoversOnlyAfterAnExtraGigabyte() {
    #expect(DiskSpace.nearlyFull.next(freeBytes: 2 * gigabyte - 1) == .nearlyFull)
    #expect(DiskSpace.nearlyFull.next(freeBytes: 2 * gigabyte) == .low)
    #expect(DiskSpace.low.next(freeBytes: 6 * gigabyte - 1) == .low)
    #expect(DiskSpace.low.next(freeBytes: 6 * gigabyte) == .enough)
    #expect(DiskSpace.nearlyFull.next(freeBytes: 6 * gigabyte) == .enough)
}

@Test func unreadableFreeSpaceKeepsTheCurrentLevel() {
    #expect(DiskSpace.low.next(freeBytes: nil) == .low)
    #expect(DiskSpace.enough.next(freeBytes: nil) == .enough)
}

@Test func lowDiskStopsVideoAndNearlyFullStopsCaptureWithoutChangingSwitches() {
    let gate = AwayGate()
    let saved = RecordingState(callMode: true, visualRecordEnabled: true)

    #expect(gate.setDiskSpace(.low))
    let low = gate.adjusted(saved)
    #expect(!low.recordsScreenPixels)
    #expect(low.recordsScreen)
    #expect(!low.isStopped)

    #expect(gate.setDiskSpace(.nearlyFull))
    let full = gate.adjusted(saved)
    #expect(full.isStopped)
    #expect(!full.recordsScreen)
    #expect(!full.paused)
    #expect(!gate.isAway)

    #expect(gate.setDiskSpace(.enough))
    #expect(!gate.setDiskSpace(.enough))
    #expect(gate.adjusted(saved) == saved)
}

@Test func diskHoldReachesInputCallbacksBeforeTheRecorderUpdate() {
    let gate = AwayGate()
    let audio = gate.audioCheck
    let video = gate.videoCheck
    #expect(!audio())
    #expect(!video())

    gate.setDiskSpace(.low)
    #expect(!audio())
    #expect(video())

    gate.setDiskSpace(.nearlyFull)
    #expect(audio())
    #expect(video())
    #expect(!gate.isAway)
    #expect(!gate.stopsAudio)

    gate.set(.displayAsleep, active: true)
    gate.setDiskSpace(.enough)
    #expect(!audio())
    #expect(video())
    gate.set(.displayAsleep, active: false)
    #expect(!video())
}

@Test func diskNotesDescribeTheRecoveryThresholdWhileSpaceIsReturning() {
    let almostFull = DiskSpace.nearlyFull.next(freeBytes: 1_500_000_000)
    #expect(almostFull.note == "disk almost full: recording paused until 2 GB is free")
    let low = DiskSpace.low.next(freeBytes: 5_500_000_000)
    #expect(low.note == "low disk space: the video hold ends at 6 GB free")
}
