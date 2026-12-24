import Foundation
import Testing

@testable import RecallAudio

private let prefix = "system audio survey totals: "

@Test func audioSurveyCountsSeparateDeadlineOutcomesFromStageReturns() {
    var counts = AudioSurveyCounts()
    counts.listing.attempts = 3
    counts.listing.finish(.milliseconds(12))
    counts.listing.finish(.milliseconds(13))
    counts.privacy.attempts = 1
    counts.privacy.finish(.milliseconds(87))
    counts.record(SurveyOutcome<Void>.failed(CancellationError()))
    counts.record(SurveyOutcome<Void>.failed(CocoaError(.featureUnsupported)))
    counts.record(SurveyOutcome<Void>.timedOut)
    #expect(
        counts.line == prefix
            + "listing 3 attempts, 2 finished, 25 ms elapsed, "
            + "privacy 1 attempts, 1 finished, 87 ms elapsed, "
            + "surveys 0 completed, 1 failed, 1 cancelled, 1 timed out"
    )
    counts.listing.finish(.milliseconds(5001))
    #expect(counts.line.contains("listing 3 attempts, 3 finished, 5026 ms elapsed"))
    #expect(counts.line.hasSuffix("surveys 0 completed, 1 failed, 1 cancelled, 1 timed out"))
}

@Test func audioSurveyCountsAreOffByDefault() async throws {
    let timer = TestTimer()
    defer {
        timer.setFiresAtOnce(true)
        timer.releaseAll()
    }
    let input = SystemAudioInput(
        silencedApps: { AudioSilence(bundleIDs: []) },
        source: FakeSystemAudioSource(apps: []),
        runningApps: { [] },
        refreshInterval: nil,
        deadline: SurveyDeadline(sleep: { _ in await timer.wait() }),
        sourceDeadline: .anHour,
        filterDeadline: .anHour,
        logSurvey: { _ in }
    )
    try await input.start(onSamples: { _ in }, onStop: { _ in })
    await input.refreshFilter()
    let details = input.statusDetails()
    await input.stop()
    #expect(!details.isEmpty)
    #expect(!details.contains { $0.hasPrefix(prefix) })
}

@Test func audioSurveyCountsUseSessionTimeAndExcludeWindowDetails() async throws {
    let clock = TestClock(Date(timeIntervalSince1970: 0))
    let source = FakeSystemAudioSource(apps: [ListedApp(processID: 9876, bundleID: "hidden")])
    let timer = TestTimer()
    defer {
        timer.setFiresAtOnce(true)
        timer.releaseAll()
    }
    let input = SystemAudioInput(
        silencedApps: {
            clock.set(clock.now.addingTimeInterval(0.125))
            return AudioSilence(
                bundleIDs: [],
                everything: true,
                reason: "hidden",
                details: ["hidden"]
            )
        },
        source: source,
        runningApps: { [] },
        now: { clock.instant },
        refreshInterval: nil,
        deadline: SurveyDeadline(sleep: { _ in await timer.wait() }),
        sourceDeadline: .anHour,
        filterDeadline: .anHour,
        ledger: AudioHoldLedger(now: { clock.instant }, write: { _ in }),
        reportsSurveyCounts: true,
        logSurvey: { _ in }
    )
    try await input.start(onSamples: { _ in }, onStop: { _ in })
    let first = input.statusDetails().filter { $0.hasPrefix(prefix) }
    let previous = input.lock.withLock { input.session }
    clock.moveWallClock(by: -300)
    await input.refreshFilter()
    source.setListingFails(true)
    await input.refreshFilter()
    let lines = input.statusDetails().filter { $0.hasPrefix(prefix) }
    await input.stop()
    #expect(!input.statusDetails().contains { $0.hasPrefix(prefix) })
    #expect(
        lines == [
            prefix + "listing 3 attempts, 3 finished, 0 ms elapsed, "
                + "privacy 2 attempts, 2 finished, 250 ms elapsed, "
                + "surveys 2 completed, 1 failed, 0 cancelled, 0 timed out"
        ]
    )
    source.setListingFails(false)
    try await input.start(onSamples: { _ in }, onStop: { _ in })
    input.countSurvey(session: previous) { $0.listing.finish(.seconds(99)) }
    let restarted = input.statusDetails().filter { $0.hasPrefix(prefix) }
    await input.stop()
    #expect(first.count == 1)
    #expect(restarted == first)
}
