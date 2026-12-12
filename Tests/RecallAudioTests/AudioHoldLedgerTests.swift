import Foundation
import RecallCore
import Testing

@testable import RecallAudio

final class LedgerClock: @unchecked Sendable {
    private let lock = NSLock()
    private var current = ContinuousClock.now

    var now: ContinuousClock.Instant { lock.withLock { current } }

    func advance(_ duration: Duration) {
        lock.withLock { current += duration }
    }
}

final class LedgerLines: @unchecked Sendable {
    private let lock = NSLock()
    private var collected: [String] = []

    var lines: [String] { lock.withLock { collected } }

    func add(_ line: String) {
        lock.withLock { collected.append(line) }
    }
}

@Test func theLedgerLogsAtMostOneLineASecondWithCountsOnly() {
    let clock = LedgerClock()
    let lines = LedgerLines()
    let ledger = AudioHoldLedger(now: { clock.now }, write: { lines.add($0) })
    ledger.restart()

    ledger.received(0.5)
    ledger.received(0.5)
    ledger.dropped(.listChange, 0.25)
    clock.advance(.milliseconds(1_100))
    ledger.released(0.75)

    #expect(
        lines.lines == [
            "system audio hold: 0.5 s received, 0.0 s released, none dropped",
            "system audio hold: 0.5 s received, 0.8 s released, 0.2 s dropped (list change 0.2 s)",
        ]
    )
    #expect(
        ledger.snapshot.summary(held: 0)
            == "1.0 s received, 0.0 s held, 0.8 s released, 0.2 s dropped (list change 0.2 s)"
    )
}

@Test func theLedgerSaysSavingNothingOnlyAfterThirtySecondsWithNothingReleased() {
    let clock = LedgerClock()
    let ledger = AudioHoldLedger(now: { clock.now }, write: { _ in })
    ledger.restart()

    for _ in 0..<29 {
        ledger.received(1)
        ledger.dropped(.listChange, 0.7)
        ledger.dropped(.windowEvent, 0.3)
        clock.advance(.seconds(1))
    }
    #expect(ledger.savingNothing() == nil)
    clock.advance(.seconds(1))
    #expect(ledger.savingNothing() == "mostly list change")
    ledger.released(0.1)
    #expect(ledger.savingNothing() == nil)
    clock.advance(.seconds(31))
    #expect(ledger.savingNothing() == "no system audio arrived")
}

@Test func systemAudioHoldCountsWhereAListChangeDroppedHeldAudio() async throws {
    let rig = try SystemAudioRig(
        silence: AudioSilence(
            bundleIDs: [],
            whilePlaying: [
                PlaybackSilence(
                    processID: 30,
                    bundleID: "com.google.Chrome",
                    name: "Google Chrome",
                    situation: "has a window that could not be read",
                    fallback: "a Google Chrome window that could not be read"
                )
            ]
        ),
        outputWatch: FakeOutputWatch([
            AudioProcess(objectID: 7, processID: 31, parentProcessID: 30)
        ])
    )
    let watch = try #require(rig.input.outputWatch as? FakeOutputWatch)
    rig.source.setApps([ListedApp(processID: 10, bundleID: "com.example.call")])
    try await rig.recorder.start()
    await rig.recorder.apply(RecordingState(callMode: true))

    rig.source.play([10: 0.2], seconds: 2, from: rig.at(0))
    await rig.survey(at: 2)
    rig.source.play([10: 0.2], seconds: 1, from: rig.at(2))
    rig.clock.set(rig.at(3))
    watch.fire(.list)
    rig.source.play([10: 0.2], seconds: 1, from: rig.at(3))
    await rig.survey(at: 4)

    let tally = rig.input.ledger.snapshot
    #expect(abs(tally.received - 4) < 0.001)
    #expect(abs(tally.released - 2) < 0.001)
    #expect(abs((tally.drops[.listChange] ?? 0) - 2) < 0.001)
    #expect(tally.drops.keys.sorted() == [.listChange])
    #expect(
        rig.input.statusDetails().contains { $0.hasPrefix("system audio hold: 4.0 s received") }
    )
    _ = await rig.finish()
}

@Test func statusSaysSavingNothingAndNamesTheRuleWhenEverythingIsDropped() async throws {
    let ledgerClock = LedgerClock()
    let rig = try SystemAudioRig(
        silence: AudioSilence(
            bundleIDs: [],
            whilePlaying: [
                PlaybackSilence(
                    processID: 30,
                    bundleID: "com.google.Chrome",
                    name: "Google Chrome",
                    situation: "has a window that could not be read",
                    fallback: "a Google Chrome window that could not be read"
                )
            ]
        ),
        outputWatch: FakeOutputWatch([]),
        ledger: AudioHoldLedger(now: { ledgerClock.now }, write: { _ in })
    )
    rig.source.setApps([ListedApp(processID: 10, bundleID: "com.example.call")])
    try await rig.recorder.start()
    await rig.recorder.apply(RecordingState(callMode: true))

    for second in 0..<30 {
        rig.source.play([10: 0.2], seconds: 1, from: rig.at(Double(second)))
        ledgerClock.advance(.seconds(1))
        await rig.survey(at: Double(second + 1))
    }

    let line = await rig.recorder.statusLine()
    #expect(
        line
            == "system saving nothing (mostly silenced by a rule; silenced: Google Chrome has a "
            + "window that could not be read, and its sound process has not been seen), 0 clips saved"
    )
    #expect(!line.contains("recording"))
    _ = await rig.finish()
}

@Test func theLedgerAddsUpTheTimeEveryAppWasLeftOutByReason() {
    let clock = LedgerClock()
    let lines = LedgerLines()
    let ledger = AudioHoldLedger(now: { clock.now }, write: { lines.add($0) })
    ledger.restart()

    ledger.leavingOutEverything(because: .surveyLoud)
    clock.advance(.seconds(84))
    ledger.leavingOutEverything(because: .surveyLoud)
    ledger.leavingOutEverything(because: nil)
    clock.advance(.seconds(60))
    ledger.leavingOutEverything(because: .listChange)
    clock.advance(.seconds(14))

    #expect(ledger.silencedSeconds == [.surveyLoud: 84, .listChange: 14])
    #expect(lines.lines == ["system audio: every app was left out for 84.0 s (survey loud)"])
    #expect(
        ledger.snapshot.summary(held: nil, silenced: ledger.silencedSeconds)
            == "0.0 s received, 0.0 s released, none dropped, "
            + "98.0 s with every app left out (list change 14.0 s, survey loud 84.0 s)"
    )

    ledger.restart()
    #expect(ledger.silencedSeconds.isEmpty)
}

@Test func statusShowsHowLongEveryAppWasLeftOutAndHowTheSurveysRan() async throws {
    let ledgerClock = LedgerClock()
    let rig = try SystemAudioRig(
        silence: AudioSilence(
            bundleIDs: [],
            whilePlaying: [
                PlaybackSilence(
                    processID: 30,
                    bundleID: "com.google.Chrome",
                    name: "Google Chrome",
                    situation: "has a window that could not be read",
                    fallback: "a Google Chrome window that could not be read"
                )
            ]
        ),
        outputWatch: FakeOutputWatch([]),
        ledger: AudioHoldLedger(now: { ledgerClock.now }, write: { _ in })
    )
    rig.source.setApps([ListedApp(processID: 10, bundleID: "com.example.call")])
    try await rig.recorder.start()
    await rig.recorder.apply(RecordingState(callMode: true))

    for second in 0..<5 {
        ledgerClock.advance(.seconds(second == 3 ? 10 : 1))
        await rig.survey(at: Double(second + 1))
    }

    let details = await rig.recorder.statusDetails()
    #expect(
        details.contains {
            $0.hasSuffix("14.0 s with every app left out (silenced by a rule 14.0 s)")
        }
    )
    #expect(
        details.contains(
            "system audio surveys: last took 0.0 s, longest 0.0 s, longest wait for one 10.0 s"
        )
    )
    _ = await rig.finish()
}
