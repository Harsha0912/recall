import RecallCore
import Testing

@testable import RecallScreen

private let named: CaptureFilterPlan = {
    var plan = CaptureFilterPlan(includedProcessIDs: [10, 20], exceptedWindowIDs: [])
    plan.browserProcessIDs = [20]
    plan.windowByWindow = [20]
    plan.shownWindows = [2: 20]
    return plan
}()

private func listing(leavingOut windows: Set<UInt32> = []) -> CaptureFilterPlan {
    var plan = CaptureFilterPlan(includedProcessIDs: [10, 20], exceptedWindowIDs: windows)
    plan.browserProcessIDs = [20]
    return plan
}

private let owners: [UInt32: Int32] = [1: 10, 2: 20, 3: 20]
private let start = ContinuousClock.now

@Test func withTheSwitchOffStreamsNeverStartOver() {
    var way = FilterWay()
    way.wants(false)
    way.started(with: listing(), at: start)
    #expect(way.childWindows)
    #expect(!way.namesWindows)
    for minute in 0..<120 {
        let time = start + .seconds(60 * minute)
        let asks = way.startsOver(after: listing(leavingOut: [3]), owners: owners, at: time)
        #expect(!asks)
    }
}

@Test func streamsStartOverOnceTheNewWayHasBeenPossibleForAWhile() {
    var way = FilterWay()
    way.wants(true)
    way.started(with: listing(leavingOut: [1]), at: start)
    #expect(way.childWindows)
    func asks(_ plan: CaptureFilterPlan, _ seconds: Int) -> Bool {
        way.startsOver(after: plan, owners: owners, at: start + .seconds(seconds))
    }
    #expect(!asks(listing(leavingOut: [3]), 10))
    #expect(!asks(listing(leavingOut: [1]), 60))
    #expect(!asks(listing(leavingOut: [3]), 65))
    #expect(!asks(listing(leavingOut: [3]), 120))
    #expect(asks(listing(leavingOut: [3]), 125))
}

@Test func aStreamThatCannotShowTheFilterStartsOverAfterThreeChecks() {
    var way = FilterWay()
    way.wants(true)
    way.started(with: named, at: start)
    #expect(way.namesWindows)
    func asks(_ plan: CaptureFilterPlan) -> Bool {
        way.startsOver(after: plan, owners: owners, at: start)
    }
    #expect(!asks(listing(leavingOut: [1])))
    #expect(!asks(listing(leavingOut: [1])))
    #expect(!asks(named))
    #expect(!asks(listing(leavingOut: [1])))
    #expect(!asks(listing(leavingOut: [1])))
    #expect(asks(listing(leavingOut: [1])))
}

@Test func startingOverForNothingWaitsLongerEachTime() {
    var way = FilterWay()
    way.wants(true)
    var time = start
    var waits: [Int] = []
    for _ in 0..<8 {
        way.started(with: listing(leavingOut: [1]), at: time)
        var seconds = 0
        while !way.startsOver(after: listing(leavingOut: [3]), owners: owners, at: time) {
            time += .seconds(10)
            seconds += 10
            guard seconds < 10_000 else { break }
        }
        waits.append(seconds)
    }
    #expect(waits == [60, 120, 240, 480, 960, 1_800, 1_800, 1_800])
}

@Test func onlyPlannedStopsAreNotCountedAsFailures() {
    #expect(ScreenCaptureFrameSource.isPlanned(ScreenCaptureFrameSource.displaysChanged))
    #expect(ScreenCaptureFrameSource.isPlanned(ScreenCaptureFrameSource.filterWayChanged))
    #expect(!ScreenCaptureFrameSource.isPlanned(FrameSourceError.notAnswering.description))
}
