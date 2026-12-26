import Foundation
import RecallCore
import RecallStorage
import Testing
import os

@testable import RecallKit

private final class Bench: Sendable {
    private struct State {
        var time = SuspendingClock.now
        var away = false
        var pictures = 0
        var stops: [QuietStop?] = []
    }

    private let state = OSAllocatedUnfairLock(initialState: State())
    let watch: QuietWatch

    init(text: Bool = true, pictures: Bool = true) {
        let state = self.state
        watch = QuietWatch(
            isAway: { state.withLock { $0.away } },
            now: { state.withLock { $0.time } },
            onChange: { stop in state.withLock { $0.stops.append(stop) } }
        )
        watch.use(limits: .init(), pictures: { state.withLock { $0.pictures } })
        watch.expect(.init(text: text, pictures: pictures))
    }

    var parts: [QuietStop.Part?] { state.withLock { $0.stops.map { $0?.part } } }
    var last: QuietStop? { state.withLock { $0.stops.last ?? nil } }

    func away(_ away: Bool) { state.withLock { $0.away = away } }
    func skip(_ seconds: Int) { state.withLock { $0.time += .seconds(seconds) } }

    func pass(
        _ seconds: Int,
        report: ScreenTextSource.Report? = nil,
        picture: Bool = false
    ) {
        for _ in 0..<(seconds / 10) {
            skip(10)
            if let report { watch.reported(report) }
            if picture { state.withLock { $0.pictures += 1 } }
            watch.check()
        }
    }
}

private let still = ScreenTextSource.Report.captured(.unchanged, momentCount: 1)
private let changing = ScreenTextSource.Report.captured(.saved(moment()), momentCount: 2)

private func moment() -> Moment {
    Moment(
        timestamp: Date(timeIntervalSince1970: 1_800_000_000),
        appName: "Notes",
        bundleID: "com.example.notes",
        windowTitle: "Made up",
        text: "made up",
        source: .accessibility
    )
}

@Test func aScreenNobodyLooksAtIsNoticedAfterAMinuteAndClearsOnTheNextLook() throws {
    let bench = Bench()
    bench.pass(60, report: still)
    #expect(bench.parts.isEmpty)

    bench.pass(50)
    #expect(bench.parts.isEmpty)
    let before = Date()
    bench.pass(10)
    let after = Date()
    #expect(bench.parts == [.looking])
    let since = try #require(bench.last?.since)
    #expect(since >= before.addingTimeInterval(-60) && since <= after.addingTimeInterval(-60))

    bench.pass(120)
    #expect(bench.parts == [.looking], "it must say so once, not at every check")
    bench.pass(10, report: still)
    #expect(bench.parts == [.looking, nil])
}

@Test(arguments: [
    ScreenTextSource.Report.captured(.unchanged, momentCount: 1),
    .captured(.held, momentCount: 1),
    .captured(.nothingOnScreen, momentCount: 1),
    .captured(.excluded(.blockedApp(bundleID: "com.example.bank")), momentCount: 1),
    .paused,
    .needsPermission,
    .failed("made up"),
])
func anHourOfOrdinaryQuietIsNotAStop(report: ScreenTextSource.Report) {
    let bench = Bench()
    bench.pass(3_600, report: report)
    #expect(bench.parts.isEmpty)
}

@Test func nothingIsNoticedWhileRecallIsNotMeantToRecord() {
    let bench = Bench(text: false, pictures: false)
    bench.watch.asked()
    bench.pass(3_600)
    #expect(bench.parts.isEmpty)

    bench.watch.answered()
    bench.watch.expect(.init(text: true, pictures: true))
    bench.pass(50)
    #expect(bench.parts.isEmpty, "the wait starts when recording starts")
}

@Test func lockingClearsTheNoticeAndUnlockingStartsTheWaitAgain() {
    let bench = Bench()
    bench.pass(60)
    #expect(bench.parts == [.looking])

    bench.away(true)
    bench.pass(3_600)
    #expect(bench.parts == [.looking, nil])

    bench.away(false)
    bench.pass(50)
    #expect(bench.parts == [.looking, nil])
}

@Test func aCheckThatWasHeldUpItselfStartsTheWaitAgain() {
    let bench = Bench()
    bench.pass(30, report: still)
    bench.skip(600)
    bench.watch.check()
    #expect(bench.parts.isEmpty)
    bench.pass(60)
    #expect(bench.parts == [.looking])
}

@Test func missingPicturesAreNoticedOnlyWhileTheScreenKeepsChanging() {
    let bench = Bench()
    bench.pass(60, report: changing, picture: true)
    bench.pass(170, report: changing)
    #expect(bench.parts.isEmpty)
    bench.pass(10, report: changing)
    #expect(bench.parts == [.pictures])
    bench.pass(10, report: changing, picture: true)
    #expect(bench.parts == [.pictures, nil])

    let quiet = Bench()
    quiet.pass(60, report: changing, picture: true)
    quiet.pass(20, report: changing)
    quiet.pass(3_600, report: still)
    #expect(quiet.parts.isEmpty)

    let textOnly = Bench(pictures: false)
    textOnly.pass(3_600, report: changing)
    #expect(textOnly.parts.isEmpty)
}

@Test func aRecorderThatNeverAnswersIsNoticed() {
    let bench = Bench()
    bench.watch.asked()
    bench.pass(30, report: still)
    bench.watch.asked()
    bench.pass(20, report: still)
    #expect(bench.parts.isEmpty)
    bench.pass(10, report: still)
    #expect(bench.parts == [.answering])
    bench.watch.answered()
    bench.pass(10, report: still)
    #expect(bench.parts == [.answering, nil])
}

@MainActor
@Test func anOpenDialogDoesNotHoldBackTheAnswer() async {
    let bench = Bench()
    await withCheckedContinuation { done in
        bench.watch.ask({ ["fine"] }) { lines in
            #expect(lines == ["fine"])
            done.resume()
        }
        let limit = ContinuousClock.now + .seconds(300)
        while bench.watch.isWaiting, ContinuousClock.now < limit { usleep(5_000) }
        #expect(!bench.watch.isWaiting, "the answer waited for the main thread")
    }
}

@Test func aRequestLeftOverFromAPauseGetsItsWaitAgain() {
    let bench = Bench(text: false, pictures: false)
    bench.watch.asked()
    bench.pass(600)
    bench.watch.expect(.init(text: true))
    bench.pass(50, report: still)
    #expect(bench.parts.isEmpty)
    bench.pass(10, report: still)
    #expect(bench.parts == [.answering])
}

@Test func pausingClearsANoticeAtOnceSoResumingNeverBringsItBack() {
    let bench = Bench()
    bench.pass(60)
    #expect(bench.parts == [.looking])
    #expect(bench.watch.current != nil)
    bench.watch.expect(.init())
    #expect(bench.parts == [.looking, nil])
    #expect(bench.watch.current == nil)
    bench.watch.expect(.init(text: true, pictures: true))
    bench.pass(50)
    #expect(bench.parts == [.looking, nil])
}

@Test func aLongPauseAndTheMinuteAfterItAreNotAStop() {
    let bench = Bench()
    bench.pass(30, report: still)
    bench.watch.expect(.init())
    bench.pass(3_600)
    bench.watch.expect(.init(text: true, pictures: true))
    bench.pass(50)
    #expect(bench.parts.isEmpty)
    bench.pass(20, report: still)
    #expect(bench.parts.isEmpty)
}

@Test func aLongCaptureIntervalWaitsLonger() {
    #expect(QuietWatch.Limits.standard(captureInterval: 2).looking == .seconds(60))
    #expect(QuietWatch.Limits.standard(captureInterval: 120).looking == .seconds(360))
    #expect(
        QuietWatch.Limits.standard(captureInterval: .greatestFiniteMagnitude).looking
            == .seconds(86_400)
    )
}

@Test(.timeLimit(.minutes(10)))
func aSaveStuckBehindTheDatabaseIsNoticedByTheRealTimer() async throws {
    let folder = FileManager.default.temporaryDirectory
        .appendingPathComponent("recall-quiet-\(UUID().uuidString)")
    defer { try? FileManager.default.removeItem(at: folder) }
    let database = try RecallDatabase.open(in: folder, keyStore: InMemoryKeyStore())
    let stops = AsyncStream.makeStream(of: QuietStop.Part?.self)
    let watch = QuietWatch(isAway: { false }) { stops.continuation.yield($0?.part) }
    watch.use(
        limits: .init(looking: .seconds(1), check: .milliseconds(300)),
        pictures: nil
    )
    let source = ScreenTextSource(
        pipeline: CapturePipeline(
            provider: FakeSnapshotProvider([makeSnapshot("first"), makeSnapshot("second")]),
            store: database.moments,
            exclusions: .defaults
        ),
        interval: 0.02,
        isTrusted: { true },
        onReport: { watch.reported($0) }
    )
    let held = DispatchSemaphore(value: 0)
    let release = DispatchSemaphore(value: 0)
    let holder = Thread {
        try? database.inTransaction {
            held.signal()
            release.wait()
        }
    }
    holder.start()
    defer { release.signal() }
    await withCheckedContinuation { done in
        DispatchQueue.global().async {
            held.wait()
            done.resume()
        }
    }
    watch.expect(.init(text: true))
    watch.start()
    let looks = Task {
        while !Task.isCancelled {
            await source.tick()
            try? await Task.sleep(for: .milliseconds(50))
        }
    }
    defer { looks.cancel() }

    var seen = stops.stream.makeAsyncIterator()
    #expect(await seen.next() == .some(.looking))
    release.signal()
    #expect(await seen.next() == .some(nil))
}
