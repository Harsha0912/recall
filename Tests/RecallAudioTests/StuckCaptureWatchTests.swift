import Foundation
import Testing

@testable import RecallAudio

private let origin = ContinuousClock.now

private func at(_ seconds: Double) -> ContinuousClock.Instant { origin + .seconds(seconds) }

private func piece(_ level: Float, at seconds: Double) -> AudioSamples {
    AudioSamples(
        samples: Array(repeating: level, count: AudioChunk.transcriptionSampleRate),
        startedAt: Date(timeIntervalSinceReferenceDate: seconds),
        heardAt: at(seconds)
    )
}

private func hear(
    _ level: Float,
    from start: Int,
    until end: Int,
    in watch: inout StuckCaptureWatch
) {
    for second in start..<end { watch.heard(piece(level, at: Double(second))) }
}

private func suspectWatch() -> StuckCaptureWatch {
    var watch = StuckCaptureWatch()
    watch.allowedAppPlays(true, at: at(0))
    hear(0, from: 0, until: 5, in: &watch)
    return watch
}

@Test func fiveSecondsOfZerosWhileAnAllowedAppPlaysIsSuspect() {
    var watch = StuckCaptureWatch()
    watch.allowedAppPlays(true, at: at(0))

    hear(0, from: 0, until: 4, in: &watch)
    #expect(!watch.isSuspect)

    hear(0, from: 4, until: 5, in: &watch)
    #expect(watch.isSuspect)
    #expect(watch.shouldTry(at: at(5)))
}

@Test func zerosBeforeTheAppPlaysDoNotCount() {
    var watch = StuckCaptureWatch()
    hear(0, from: 0, until: 60, in: &watch)
    #expect(!watch.isSuspect)

    watch.allowedAppPlays(true, at: at(60))
    hear(0, from: 60, until: 64, in: &watch)
    #expect(!watch.isSuspect)

    hear(0, from: 64, until: 65, in: &watch)
    #expect(watch.isSuspect)
}

@Test func theFaintestSampleIsNotStuck() {
    var watch = suspectWatch()
    var faint = piece(0, at: 5)
    faint.samples[100] = 0.000001

    watch.heard(faint)

    #expect(!watch.isSuspect)
}

@Test func anAppThatStopsPlayingClearsTheSuspicion() {
    var watch = suspectWatch()

    watch.allowedAppPlays(false, at: at(5))
    #expect(!watch.isSuspect)

    watch.allowedAppPlays(true, at: at(6))
    hear(0, from: 6, until: 10, in: &watch)
    #expect(!watch.isSuspect)
}

@Test func anAppThatReallyPlaysSilenceIsTriedLessAndLessOften() {
    var watch = StuckCaptureWatch()
    watch.allowedAppPlays(true, at: at(0))
    var tries: [Int] = []

    for second in 0..<7_200 {
        watch.heard(piece(0, at: Double(second)))
        let now = at(Double(second + 1))
        guard watch.shouldTry(at: now) else { continue }
        tries.append(second + 1)
        watch.beginTry()
        watch.endTry(.onlyZeros, at: now)
    }

    #expect(Array(tries.prefix(6)) == [5, 35, 95, 215, 515, 1_115])
    #expect(tries.count <= 17)
}

@Test func soundThatKeepsBreakingOffDoesNotResetTheWaits() {
    var watch = suspectWatch()
    watch.beginTry()
    watch.endTry(.onlyZeros, at: at(5))

    hear(0.2, from: 5, until: 6, in: &watch)
    hear(0, from: 6, until: 34, in: &watch)
    #expect(watch.isSuspect)
    #expect(!watch.shouldTry(at: at(34)))
    #expect(watch.shouldTry(at: at(35)))

    watch.beginTry()
    watch.endTry(.onlyZeros, at: at(35))
    hear(0, from: 35, until: 94, in: &watch)
    #expect(!watch.shouldTry(at: at(94)))
}

@Test func steadySoundMakesTheNextWaitShortAgain() {
    var watch = suspectWatch()
    for time in [5.0, 35, 95] {
        watch.beginTry()
        watch.endTry(.onlyZeros, at: at(time))
    }

    hear(0.2, from: 95, until: 100, in: &watch)
    hear(0, from: 100, until: 300, in: &watch)
    #expect(watch.shouldTry(at: at(300)))
    watch.beginTry()
    watch.endTry(.onlyZeros, at: at(300))

    hear(0, from: 300, until: 330, in: &watch)
    #expect(watch.shouldTry(at: at(330)))
}

@Test func onlyOneTryRunsAtATime() {
    var watch = suspectWatch()
    watch.beginTry()

    #expect(!watch.shouldTry(at: at(600)))

    watch.endTry(.failed, at: at(600))
    #expect(!watch.shouldTry(at: at(601)))
    #expect(watch.shouldTry(at: at(630)))
}

@Test func aSwitchThatHeardSoundStartsCountingAgain() {
    var watch = suspectWatch()
    watch.beginTry()
    watch.endTry(.heardSound, at: at(7))

    #expect(!watch.isSuspect)

    hear(0, from: 7, until: 12, in: &watch)
    #expect(watch.isSuspect)
    #expect(!watch.shouldTry(at: at(16)))
    #expect(watch.shouldTry(at: at(17)))
}

@Test func switchesThatDoNotLastAreTriedLessAndLessOften() {
    var watch = StuckCaptureWatch()
    watch.allowedAppPlays(true, at: at(0))
    var tries: [Int] = []

    for second in 0..<600 {
        watch.heard(piece(0, at: Double(second)))
        let now = at(Double(second + 1))
        guard watch.shouldTry(at: now) else { continue }
        tries.append(second + 1)
        watch.beginTry()
        watch.endTry(.heardSound, at: now)
    }

    #expect(tries == [5, 15, 75, 195, 495])
}

@Test func pausingForgetsTheZerosAndKeepsTheWait() {
    var watch = suspectWatch()
    watch.beginTry()

    watch.pause()

    #expect(watch.isTrying)
    #expect(!watch.isSuspect)

    watch.endTry(.interrupted, at: at(6))
    watch.allowedAppPlays(true, at: at(6))
    hear(0, from: 6, until: 40, in: &watch)
    #expect(!watch.shouldTry(at: at(35)))
    #expect(watch.shouldTry(at: at(36)))
}

@Test func aNewSessionShortensALongWait() {
    var watch = suspectWatch()
    for time in [5.0, 35, 95, 215, 515] {
        watch.beginTry()
        watch.endTry(.onlyZeros, at: at(time))
    }

    watch.startOver(at: at(520))
    watch.allowedAppPlays(true, at: at(520))
    hear(0, from: 520, until: 550, in: &watch)

    #expect(!watch.shouldTry(at: at(549)))
    #expect(watch.shouldTry(at: at(550)))
}

@Test func onlyAFailedTryCallsTheCaptureStuck() {
    var watch = suspectWatch()
    #expect(!watch.isStuck)

    watch.beginTry()
    watch.endTry(.onlyZeros, at: at(5))
    #expect(!watch.isStuck)

    watch.beginTry()
    watch.endTry(.failed, at: at(6))
    #expect(watch.isStuck)

    watch.heard(piece(0.2, at: 6))
    #expect(!watch.isStuck)
}

@Test func onlyAllowedAppsCountAsPlaying() {
    let vault = ListedApp(processID: 20, bundleID: "com.example.vault")
    func process(
        _ id: Int32,
        _ bundleID: String,
        parent: Int32 = 1,
        on: Bool = true
    ) -> AudioProcess {
        AudioProcess(
            objectID: UInt32(id),
            processID: id,
            parentProcessID: parent,
            bundleID: bundleID,
            isRunningOutput: on
        )
    }
    func plays(_ processes: [AudioProcess]) -> Bool {
        StuckCaptureWatch.allowedAppPlays(in: processes, excluding: [vault], ownProcessID: 99)
    }

    #expect(plays([process(10, "com.example.call")]))
    #expect(!plays([]))
    #expect(!plays([process(10, "com.example.call", on: false)]))
    #expect(!plays([process(20, "com.example.vault")]))
    #expect(!plays([process(21, "com.example.vault.helper")]))
    #expect(!plays([process(22, "com.example.other", parent: 20)]))
    #expect(!plays([process(99, "com.example.recall")]))
    #expect(!plays([process(98, "com.example.helper", parent: 99)]))
    #expect(plays([process(20, "com.example.vault"), process(10, "com.example.call")]))
}
