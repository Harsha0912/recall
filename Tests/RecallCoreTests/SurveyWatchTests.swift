import Foundation
import Testing

@testable import RecallCore

private final class WatchRig: @unchecked Sendable {
    private let lock = NSLock()
    private var time = ContinuousClock.now
    private var written: [String] = []
    private(set) lazy var watch = SurveyWatch(
        name: "test",
        now: { [unowned self] in self.lock.withLock { self.time } },
        write: { [unowned self] line in self.lock.withLock { self.written.append(line) } }
    )

    var lines: [String] { lock.withLock { written } }

    func pass(_ seconds: Double) {
        lock.withLock { time += .milliseconds(Int(seconds * 1_000)) }
    }
}

@Test func aQuickSurveyIsTimedButNotLogged() {
    let rig = WatchRig()
    rig.watch.begin()
    rig.pass(0.2)
    rig.watch.finish()

    #expect(rig.lines.isEmpty)
    #expect(rig.watch.snapshot.summary == "last took 0.2 s, longest 0.2 s")
}

@Test func aSlowSurveyIsLoggedWithTheTimeOfEachPhase() {
    let rig = WatchRig()
    rig.watch.begin()
    rig.watch.phase("window list")
    rig.pass(0.1)
    rig.watch.phase("privacy check")
    rig.pass(4)
    rig.watch.phase("filter update")
    rig.pass(0.1)
    rig.watch.finish()

    #expect(
        rig.lines == [
            "test survey took 4.2 s (window list 0.1 s, privacy check 4.0 s, filter update 0.1 s)"
        ]
    )
}

@Test func aLongWaitBetweenSurveysIsLoggedAndKeptAsTheLongest() {
    let rig = WatchRig()
    rig.watch.begin()
    rig.watch.finish()
    rig.pass(2)
    rig.watch.begin()
    rig.watch.finish()
    rig.pass(9.7)
    rig.watch.begin()
    rig.watch.finish()

    #expect(rig.lines == ["test survey: none started for 9.7 s"])
    #expect(
        rig.watch.snapshot.summary
            == "last took 0.0 s, longest 0.0 s, longest wait for one 9.7 s"
    )
}

@Test func aWaitThatNobodyWasWaitingThroughIsNotCounted() {
    let rig = WatchRig()
    rig.watch.begin()
    rig.watch.finish()
    rig.pass(60)
    rig.watch.begin(afterWaiting: false)
    rig.watch.finish()

    #expect(rig.lines.isEmpty)
    #expect(rig.watch.snapshot.longestWait == nil)
}

@Test func aSurveyThatIsStillRunningShowsItsPhase() {
    let rig = WatchRig()
    rig.watch.begin()
    rig.watch.phase("privacy check")
    rig.pass(6)

    #expect(
        rig.watch.snapshot.summary == "none finished yet, one running for 6.0 s (privacy check)"
    )
    rig.watch.finish()
    rig.watch.restart()
    #expect(rig.watch.snapshot.summary == nil)
}
