import Foundation
import Testing

@testable import RecallAudio

@Test func audioSampleBalanceReconcilesRoundedReasonsAndOneSampleDrift() {
    let step = 1.0 / Double(AudioChunk.transcriptionSampleRate)
    var tally = AudioTally(
        received: 1750.1,
        released: 1722.1,
        drops: [.guardPlaying: 21.34, .settling: 6.44, .windowEvent: 0.12]
    )
    let ordinary = tally.summary(held: 0.1)
    #expect(
        ordinary.contains(
            "27.9 s dropped (guard playing 21.3 s, window event 0.1 s, filter settling 6.4 s)"
        )
    )
    let line = tally.sampleBalance(held: 0.1)
    #expect(
        line.contains("received 28001600, released 27553600, held 1600, dropped 446400, delta 0")
    )
    #expect(line.contains("guard playing 341440"))
    #expect(line.contains("filter settling 103040"))
    #expect(line.contains("window event 1920"))
    for reason in AudioDrop.allCases { #expect(line.contains("\(reason.rawValue) ")) }
    tally.received += step
    #expect(tally.sampleBalance(held: 0.1).contains("delta 1 ("))
    tally.released += 2 * step
    #expect(tally.sampleBalance(held: 0.1).contains("delta -1 ("))
}

@Test func audioSampleBalanceToleratesAccumulatedBufferRounding() {
    var tally = AudioTally()
    for _ in 0..<90_000 {
        tally.received += 0.02
    }
    tally.released = 1799
    let line = tally.sampleBalance(held: 1)
    #expect(line.contains("received 28800000, released 28784000, held 16000, dropped 0, delta 0"))
}

@Test func audioSampleBalanceRejectsInvalidDurations() {
    for value in [Double.nan, .infinity, .greatestFiniteMagnitude, -1, 0.5 / 16000] {
        #expect(AudioTally(received: value).sampleBalance(held: 0).hasSuffix("unavailable"))
        #expect(AudioTally(drops: [.away: value]).sampleBalance(held: 0).hasSuffix("unavailable"))
    }
}

@Test(arguments: [false, true])
func audioSampleBalanceOnlyAppearsDuringMarkedCapture(marked: Bool) async throws {
    let clock = TestClock(Date(timeIntervalSince1970: 0))
    let source = FakeSystemAudioSource(
        apps: [ListedApp(processID: 9876, bundleID: "hidden")],
        heard: { clock.heard(at: $0) }
    )
    let silence: SilencedApps = {
        AudioSilence(bundleIDs: [], everything: true, reason: "hidden")
    }
    #expect(!SystemAudioInput(silencedApps: silence, source: source).reportsSurveyCounts)
    let input = SystemAudioInput(
        silencedApps: silence,
        source: source,
        runningApps: { [] },
        now: { clock.instant },
        refreshInterval: nil,
        deadline: .anHour,
        sourceDeadline: .anHour,
        filterDeadline: .anHour,
        ledger: AudioHoldLedger(now: { clock.instant }, write: { _ in }),
        reportsSurveyCounts: marked,
        logSurvey: { _ in }
    )
    try await input.start(
        onSamples: { _ in Issue.record("Excluded samples released") },
        onStop: { _ in }
    )
    source.push([0], startingAt: clock.now)
    let prefix = "system audio balance: "
    let details = input.statusDetails()
    await input.stop()
    #expect(!input.statusDetails().contains { $0.hasPrefix(prefix) })
    #expect(details.contains { $0.hasPrefix("system audio hold: ") })
    let lines = details.filter { $0.hasPrefix(prefix) }
    #expect(lines.count == (marked ? 1 : 0))
    if marked {
        let line = try #require(lines.first)
        #expect(line.contains("received 1, released 0, held 0, dropped 1, delta 0"))
        #expect(line.contains("silenced by a rule 1"))
        #expect(!line.contains("hidden") && !line.contains("9876"))
    }
}
