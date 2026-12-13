import Foundation
import RecallCore
import RecallEmbeddings
import RecallStorage
import Testing

@testable import RecallKit

private let schedule = DigestSchedule(hour: 3, calendar: digestCalendar)

@Test func nothingIsDueBeforeTheHour() {
    let early = DigestFixture.date("2026-12-12", hour: 2, minute: 59)

    #expect(schedule.dueDays(now: early, written: [], state: DigestState()).isEmpty)
}

@Test func afterTheHourYesterdayComesFirstThenAtMostThreeMissedDays() {
    let now = DigestFixture.date("2026-12-12", hour: 3)

    let due = schedule.dueDays(now: now, written: ["2026-12-10"], state: DigestState())

    #expect(due == ["2026-12-11", "2026-12-09"])
}

@Test func emptyDeletedAndTwiceFailedDaysAreNotTriedAgain() {
    var state = DigestState()
    state.skipped = ["2026-12-11": .nothingRecorded, "2026-12-10": .deleted]
    state.attempts = ["2026-12-09": DigestSchedule.maximumAttempts]

    let due = schedule.dueDays(
        now: DigestFixture.date("2026-12-12", hour: 9),
        written: [],
        state: state
    )

    #expect(due.isEmpty)
}

@Test func catchUpAfterMissedNightsWritesEachMissingDayOnce() async throws {
    let fixture = try DigestFixture()
    defer { fixture.remove() }
    for day in ["2026-12-08", "2026-12-09", "2026-12-11"] {
        try fixture.addMoment(day, hour: 14)
        try fixture.addSpeech(day, hour: 14, text: "Review the plan.")
    }
    let generator = FakeDigestGenerator(answers: [goodDigestAnswer, goodDigestAnswer])
    let job = fixture.job(generator)
    let wake = DigestFixture.date("2026-12-12", hour: 8)

    let report = await job.run(now: wake)
    let again = await job.run(now: wake.addingTimeInterval(3_600))

    #expect(report.written == ["2026-12-11", "2026-12-09"])
    #expect(report.empty == ["2026-12-10"])
    #expect(again.summary == "nothing to do")
    #expect(fixture.digests.days() == ["2026-12-09", "2026-12-11"])
    #expect(await generator.prompts.count == 2)
    #expect(await generator.stops == 2)
    let state = try DigestStateFile.read(in: fixture.folder)
    #expect(state.lastWrittenDay == "2026-12-11")
    #expect(state.skipped["2026-12-10"] == .nothingRecorded)
}

@Test func aFailedDayIsRecordedAndTriedOnlyTwice() async throws {
    let fixture = try DigestFixture()
    defer { fixture.remove() }
    try fixture.addMoment("2026-12-11", hour: 14)
    try fixture.addSpeech("2026-12-11", hour: 14, text: "Review the plan.")
    let generator = FakeDigestGenerator(answers: ["crash", "junk", goodDigestAnswer])
    let job = fixture.job(generator)
    let now = DigestFixture.date("2026-12-12", hour: 4)

    let first = await job.run(now: now)
    let second = await job.run(now: now)
    let third = await job.run(now: now)

    #expect(first.failed["2026-12-11"]?.contains("crashed") == true)
    #expect(second.failed["2026-12-11"]?.contains("not JSON") == true)
    #expect(third.summary == "nothing to do")
    let state = try DigestStateFile.read(in: fixture.folder)
    #expect(state.lastFailure?.day == "2026-12-11")
    #expect(state.lastFailure?.message.contains("No file was written") == true)
}

@Test func aStopDuringTheModelRunEndsTheRunWithoutUsingAnAttempt() async throws {
    let fixture = try DigestFixture()
    defer { fixture.remove() }
    try fixture.addMoment("2026-12-11", hour: 14)
    try fixture.addSpeech("2026-12-11", hour: 14, text: "Review the plan.")
    try fixture.addMoment("2026-12-10", hour: 14)
    let stop = StopFlag()
    let generator = FakeDigestGenerator(answers: ["stopped", goodDigestAnswer])
    await generator.setOnGenerate { stop.set() }
    let job = fixture.job(generator, shouldStop: { stop.isSet })

    let report = await job.run(now: DigestFixture.date("2026-12-12", hour: 4))

    #expect(report.stoppedEarly)
    #expect(report.written.isEmpty)
    #expect(await generator.prompts.count == 1)
    #expect(await generator.stops == 1)
    #expect(!fixture.digests.exists(day: "2026-12-11"))
    let state = try DigestStateFile.read(in: fixture.folder)
    #expect(state.attempts["2026-12-11"] == 0)
    #expect(state.attempts["2026-12-10"] == nil)
}

@Test func anUnreadableStateFileMeansNoRunAndSaysSo() async throws {
    let fixture = try DigestFixture()
    defer { fixture.remove() }
    try fixture.addMoment("2026-12-11", hour: 14)
    try fixture.addSpeech("2026-12-11", hour: 14, text: "Review the plan.")
    try Data("{not json".utf8).write(to: DigestStateFile.url(in: fixture.folder))
    let generator = FakeDigestGenerator(answers: [goodDigestAnswer])

    let report = await fixture.job(generator).run(now: DigestFixture.date("2026-12-12", hour: 4))

    #expect(report.problem?.contains("cannot be read") == true)
    #expect(await generator.prompts.isEmpty)
    #expect(
        try String(contentsOf: DigestStateFile.url(in: fixture.folder), encoding: .utf8)
            == "{not json"
    )
    #expect(throws: DigestFailure.self) { try DigestStateFile.update(in: fixture.folder) { _ in } }
}

@Test func aSecondDigestRunWaitsForTheWorkerLock() async throws {
    let fixture = try DigestFixture()
    defer { fixture.remove() }
    try fixture.addMoment("2026-12-11", hour: 14)
    try fixture.addSpeech("2026-12-11", hour: 14, text: "Review the plan.")
    let held = try #require(try ProcessLock.digestWorker.tryAcquire(in: fixture.folder))
    defer { held.release() }
    try FileManager.default.createDirectory(
        at: fixture.digests.url,
        withIntermediateDirectories: true
    )
    let partial = fixture.digests.url.appendingPathComponent(
        ".recall-digest.2026-12-11.\(UUID()).partial"
    )
    try Data("pending".utf8).write(to: partial)
    let generator = FakeDigestGenerator(answers: [goodDigestAnswer])

    let report = await fixture.job(generator).run(now: DigestFixture.date("2026-12-12", hour: 4))
    #expect(FileManager.default.fileExists(atPath: partial.path))

    #expect(report.problem == DigestFailure.busy.description)
    #expect(await generator.prompts.isEmpty)
}

final class StopFlag: @unchecked Sendable {
    private let lock = NSLock()
    private var value = false

    var isSet: Bool { lock.withLock { value } }

    func set() { lock.withLock { value = true } }
}

private func decide(
    tier: HardwareTier = .heavy,
    enabled: Bool = true,
    callMode: Bool = false,
    batteryLow: Bool = false,
    busy: Bool = false,
    modelReady: Bool = true,
    workerFound: Bool = true
) -> DigestDecision {
    DigestPolicy.decide(
        settings: DigestSettings(enabled: enabled),
        tier: tier,
        callMode: callMode,
        batteryLow: batteryLow,
        busy: busy,
        modelReady: modelReady,
        workerFound: workerFound
    )
}

@Test func theDigestRunsOnlyWhenEverythingAllowsIt() {
    #expect(decide() == .run)
    #expect(decide(tier: .light) == .off(DigestPolicy.lightTierReason))
    #expect(decide(tier: .light, callMode: true) == .off(DigestPolicy.lightTierReason))
    #expect(decide(enabled: false) == .off(DigestPolicy.disabledReason))
    #expect(decide(callMode: true) == .wait("waiting: call mode is on"))
    #expect(decide(callMode: true, modelReady: false) == .wait("waiting: call mode is on"))
    #expect(decide(modelReady: false) == .download)
    #expect(decide(batteryLow: true) == .wait("waiting: the battery is below half"))
    #expect(decide(busy: true) == .wait("waiting: Recall is busy with upkeep"))
    #expect(decide(workerFound: false) == .off(DigestFailure.workerMissing.description))
}

@Test func theStatusLineSaysWhatTheDigestIsDoing() throws {
    let models = FileManager.default.temporaryDirectory
        .appendingPathComponent("recall-digest-models-\(UUID().uuidString)")
    defer { try? FileManager.default.removeItem(at: models) }
    let worker = URL(fileURLWithPath: "/bin/cat")
    func setup(tier: HardwareTier = .heavy, enabled: Bool = true) -> DigestSetup {
        DigestSetup(
            settings: DigestSettings(enabled: enabled),
            tier: tier,
            folder: ModelFolder(root: models),
            worker: worker
        )
    }
    var state = DigestState()

    #expect(setup(tier: .light).statusLine(state: .success(state)) == DigestPolicy.lightTierReason)
    #expect(setup(enabled: false).statusLine(state: .success(state)) == DigestPolicy.disabledReason)
    state.downloadFraction = 0.42
    #expect(
        setup().statusLine(state: .success(state))
            == "on, waiting for the model download (5.0 GB, 42% done)"
    )
    state.downloadFailures = DigestSetup.maximumDownloadFailures
    #expect(setup().statusLine(state: .success(state)).contains("is not tried again on its own"))
    let unreadable = setup().statusLine(state: .failure(DigestFailure.stateUnreadable("bad")))
    #expect(unreadable.hasPrefix("on, but digest-status.json cannot be read"))

    let model = DigestModel.standard
    try FileManager.default.createDirectory(
        at: ModelFolder(root: models).url(repository: model.repository, revision: model.revision),
        withIntermediateDirectories: true
    )
    state = DigestState()
    state.written(day: "2026-12-11", at: Date(timeIntervalSince1970: 0))
    state.failed(day: "2026-12-10", message: "The model process failed: it crashed.", at: .now)
    #expect(
        setup().statusLine(state: .success(state))
            == "on, last written for 2026-12-11, from 3:00 each day; "
            + "last failure for 2026-12-10: The model process failed: it crashed."
    )
}

@Test func failedDownloadsWaitLongerEachTimeAndStopAfterFive() {
    let setup = DigestSetup(settings: DigestSettings(enabled: true), tier: .heavy)
    let failedAt = Date(timeIntervalSince1970: 1_000_000)
    var state = DigestState()
    #expect(setup.mayDownload(state: state, now: failedAt))

    state.downloadFailures = 1
    state.downloadFailedAt = failedAt
    #expect(!setup.mayDownload(state: state, now: failedAt.addingTimeInterval(3_599)))
    #expect(setup.mayDownload(state: state, now: failedAt.addingTimeInterval(3_600)))
    state.downloadFailures = 3
    #expect(!setup.mayDownload(state: state, now: failedAt.addingTimeInterval(4 * 3_600 - 1)))
    #expect(setup.mayDownload(state: state, now: failedAt.addingTimeInterval(4 * 3_600)))
    state.downloadFailures = DigestSetup.maximumDownloadFailures
    #expect(!setup.mayDownload(state: state, now: failedAt.addingTimeInterval(1e7)))
}

@Test func theDownloadNeedsTheModelSizeAndAMarginFree() throws {
    let setup = DigestSetup(settings: DigestSettings(enabled: true), tier: .heavy)
    let needed = Int64(setup.model.downloadBytes) + DigestSetup.spaceMargin

    #expect(throws: DigestFailure.notEnoughSpace(needed: needed, free: needed - 1)) {
        try setup.checkSpace(free: needed - 1)
    }
    try setup.checkSpace(free: needed)
}

@Test func aConcurrentDownloadDoesNotStartAnotherFetchAndRechecksTheCache() async throws {
    let root = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
    defer { try? FileManager.default.removeItem(at: root) }
    let model = DigestModel.standard
    let folder = ModelFolder(root: root) { _ in
        Issue.record("Unexpected network fetch")
        throw DigestFailure.modelMissing
    }
    let lock = try #require(try ProcessLock.digestDownload.tryAcquire(in: root))
    await #expect(throws: DigestFailure.downloadBusy) { try await model.download(into: folder) }
    let file = model.fileURL(in: folder)
    try FileManager.default.createDirectory(
        at: file.deletingLastPathComponent(),
        withIntermediateDirectories: true
    )
    try Data("fixture".utf8).write(to: file)
    lock.release()
    let result = try await model.download(into: folder)
    #expect(result == file)
    #expect(try Data(contentsOf: result) == Data("fixture".utf8))
}

@Test(arguments: [nil, "2026-12-11"] as [String?])
func aSuccessfulDownloadClearsOnlyDownloadFailures(day: String?) {
    var state = DigestState()
    state.failed(day: day, message: "failed", at: .now)
    state.downloadFailures = 1
    state.downloadFailedAt = .now
    state.downloadFraction = 0.5
    state.downloadSucceeded()
    #expect(state.downloadFailures == 0)
    #expect(state.downloadFailedAt == nil)
    #expect(state.downloadFraction == nil)
    #expect((state.lastFailure == nil) == (day == nil))
}

@Test func revokingConsentStopsCatchUpWithoutChargingAnyDay() async throws {
    let fixture = try DigestFixture(plainCopies: true)
    defer { fixture.remove() }
    let now = DigestFixture.date("2026-12-12", hour: 4)
    let day = "2026-12-11"
    try fixture.addMoment(day, hour: 9)
    try fixture.addSpeech(day, hour: 9, text: "Review the plan.")
    try fixture.addMoment("2026-12-10", hour: 9)
    try DigestStateFile.update(in: fixture.folder) { $0.attempts[day] = 1 }
    let generator = FakeDigestGenerator(answers: [goodDigestAnswer])
    await generator.setBlocks()
    let job = fixture.job(generator)
    let due = try job.dueDays(now: now)
    let run = Task { await job.run(now: now) }
    await generator.waitForCall()
    try Data("{}".utf8).write(to: ConfigFile.url(in: fixture.folder))
    await generator.release()
    let report = await run.value
    #expect(report.stoppedEarly)
    #expect(report.failed.isEmpty)
    #expect(report.written.isEmpty)
    #expect(try job.dueDays(now: now) == due)
    let state = try DigestStateFile.read(in: fixture.folder)
    #expect(state.attempts == [day: 1])
    #expect(state.lastFailure == nil)
    #expect(!fixture.digests.exists(day: day))
    let plain = try #require(fixture.digests.plainURL(day: day))
    #expect(!FileManager.default.fileExists(atPath: plain.path))
}
