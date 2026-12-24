import Foundation
import Testing

@testable import RecallAudio

@Test func audioDeliverySeparatesArrivalJitterFromMediaGaps() {
    let t = ContinuousClock.now
    var tally = AudioDelivery()
    tally.begin(session: 7, at: t + .seconds(1))
    tally.record(at: t + .seconds(4), pts: 54321, input: 2, output: 32000)
    tally.record(at: t + .seconds(7), pts: 54323, input: 1, output: 16000)
    tally.record(at: t + .seconds(8), pts: 54325, input: 2, output: 32000)
    tally.record(at: t + .seconds(9), pts: 54326.75, input: 1, output: 16000)
    let line = tally.line(requestedAt: t, now: t + .seconds(10))
    #expect(line.contains("1 starts, 4 callbacks, 10.000 s elapsed, 1.000 s before start"))
    #expect(line.contains("first after 3.000 s, first buffer 2.000 s, tail 1.000 s"))
    #expect(line.contains("arrival gaps 2.000 s, overlaps 1.000 s"))
    #expect(line.contains("media gaps 1.000 s, overlaps 0.250 s"))
    #expect(line.contains("6.000 s input, 6.000 s output (96000 samples)"))
    #expect(!line.contains("54321"))
}

@Test func audioDeliveryDoesNotCountMissingPCMAsAGap() {
    let t = ContinuousClock.now
    var tally = AudioDelivery()
    tally.begin(session: 1, at: t)
    tally.record(at: t + .seconds(1), pts: 0, input: 1, output: 16000)
    tally.record(at: t + .seconds(2), pts: 1, input: nil, output: nil)
    tally.record(at: t + .seconds(3), pts: 2, input: 1, output: 16000)
    let line = tally.line(requestedAt: t, now: t + .seconds(3))
    #expect(line.contains("arrival gaps 0.000 s, overlaps 0.000 s"))
    #expect(line.contains("media gaps 0.000 s, overlaps 0.000 s"))
    #expect(line.contains("1 PCM errors, 2.000 s input, 2.000 s output"))
    tally.record(at: t + .seconds(5), pts: 4, input: 1, output: 16000)
    let resumed = tally.line(requestedAt: t, now: t + .seconds(5))
    #expect(resumed.contains("arrival gaps 1.000 s, overlaps 0.000 s"))
    #expect(resumed.contains("media gaps 1.000 s, overlaps 0.000 s"))
}

@Test func audioDeliverySeparatesFailuresAndResetsOnRestart() {
    let t = ContinuousClock.now
    var tally = AudioDelivery()
    tally.begin(session: 1, at: t)
    tally.record(at: t + .seconds(1), pts: 0, input: 1, output: nil)
    tally.record(at: t + .seconds(2), pts: 1, input: nil, output: nil)
    tally.record(at: t + .seconds(3), pts: 10, input: 1, output: 0)
    tally.record(at: t + .seconds(4), pts: .nan, input: 1, output: 16000)
    tally.record(at: t + .seconds(5), pts: 20, input: 1, output: 15984)
    let line = tally.line(requestedAt: t, now: t + .seconds(5))
    #expect(line.contains("media gaps 0.000 s, overlaps 0.000 s"))
    #expect(line.contains("1 missing PTS, 1 PCM errors"))
    #expect(line.contains("4.000 s input, 1.999 s output (31984 samples)"))
    #expect(line.contains("1 conversion errors, 1 empty outputs"))

    let next = t + .seconds(6)
    tally.begin(session: 3, at: next)
    #expect(tally.session == 3)
    let waiting = tally.line(requestedAt: next, now: next + .seconds(1))
    #expect(waiting.contains("2 starts, 0 callbacks, 1.000 s elapsed"))
    #expect(waiting.hasSuffix("waiting for first callback"))
    tally.record(at: next + .seconds(2), pts: 0, input: 1, output: 16000)
    let resumed = tally.line(requestedAt: next, now: next + .seconds(2))
    #expect(resumed.contains("media gaps 0.000 s, overlaps 0.000 s"))
    #expect(resumed.contains("0 missing PTS, 0 PCM errors, 1.000 s input, 1.000 s output"))
    #expect(resumed.contains("0 conversion errors, 0 empty outputs"))
}

@Test func audioDeliveryKeepsExcludedTimeSeparateFromDroppedSamples() async throws {
    #expect(ScreenCaptureAudioSource().delivery == nil)
    #expect(ScreenCaptureAudioSource(reportsDelivery: true).delivery != nil)
    let clock = TestClock(Date(timeIntervalSince1970: 0))
    let ledger = AudioHoldLedger(now: { clock.instant }, write: { _ in })
    var tally = AudioDelivery()
    tally.begin(session: 1, at: clock.instant)
    tally.record(at: clock.instant + .milliseconds(100), pts: 0, input: 0.1, output: 1600)
    let source = FakeSystemAudioSource(apps: [], delivery: tally, heard: { clock.heard(at: $0) })
    let input = SystemAudioInput(
        silencedApps: { AudioSilence(bundleIDs: [], everything: true) },
        source: source,
        runningApps: { [] },
        now: { clock.instant },
        refreshInterval: nil,
        deadline: .anHour,
        sourceDeadline: .anHour,
        filterDeadline: .anHour,
        ledger: ledger,
        logSurvey: { _ in }
    )
    try await input.start(
        onSamples: { _ in Issue.record("Excluded samples released") },
        onStop: { _ in }
    )
    clock.set(clock.wall(at: 0.1))
    source.push(Array(repeating: 0, count: 1600), startingAt: clock.wall(at: 0))
    clock.set(clock.wall(at: 4))
    clock.moveWallClock(by: -20)
    let details = input.statusDetails()
    await input.stop()
    #expect(ledger.snapshot.received == 0.1)
    #expect(ledger.snapshot.drops[.silenced] == 0.1)
    #expect(ledger.snapshot.released == 0)
    #expect(ledger.silencedSeconds[.silenced] == 4)
    #expect(details.contains { $0.contains("4.0 s with every app left out") })
    #expect(details.contains { $0.contains("tail 3.900 s") && $0.contains("0.100 s output") })
    #expect(!input.statusDetails().contains { $0.hasPrefix("system audio delivery:") })
}
