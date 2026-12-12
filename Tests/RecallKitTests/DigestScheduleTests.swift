import Foundation
import RecallCore
import RecallEmbeddings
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
    }
    let generator = FakeDigestGenerator(answers: [goodDigestAnswer, goodDigestAnswer])
    let job = DigestJob(
        dataDirectory: fixture.folder,
        database: fixture.database,
        generator: generator,
        schedule: schedule
    )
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
    let generator = FakeDigestGenerator(answers: ["crash", "junk", goodDigestAnswer])
    let oneDay = DigestSchedule(hour: 3, calendar: digestCalendar)
    let job = DigestJob(
        dataDirectory: fixture.folder,
        database: fixture.database,
        generator: generator,
        schedule: oneDay
    )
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

@Test func aStopRequestEndsTheRunWithoutUsingAnAttempt() async throws {
    let fixture = try DigestFixture()
    defer { fixture.remove() }
    try fixture.addMoment("2026-12-11", hour: 14)
    let job = DigestJob(
        dataDirectory: fixture.folder,
        database: fixture.database,
        generator: FakeDigestGenerator(answers: [goodDigestAnswer]),
        schedule: schedule,
        shouldStop: { true }
    )

    let report = await job.run(now: DigestFixture.date("2026-12-12", hour: 4))

    #expect(report.stoppedEarly)
    #expect(report.written.isEmpty)
    #expect(!fixture.digests.exists(day: "2026-12-11"))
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

    #expect(setup(tier: .light).statusLine(state: state) == DigestPolicy.lightTierReason)
    #expect(setup(enabled: false).statusLine(state: state) == DigestPolicy.disabledReason)
    state.downloadFraction = 0.42
    #expect(
        setup().statusLine(state: state)
            == "on, waiting for the model download (5.0 GB, 42% done)"
    )

    let model = DigestModel.standard
    try FileManager.default.createDirectory(
        at: ModelFolder(root: models).url(repository: model.repository, revision: model.revision),
        withIntermediateDirectories: true
    )
    state = DigestState()
    state.written(day: "2026-12-11", at: Date(timeIntervalSince1970: 0))
    state.failed(day: "2026-12-10", message: "The model process failed: it crashed.", at: .now)
    #expect(
        setup().statusLine(state: state)
            == "on, last written for 2026-12-11, at 3:00 each night; "
            + "last failure for 2026-12-10: The model process failed: it crashed."
    )
}
