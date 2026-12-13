import Foundation
import RecallStorage
import Testing

@testable import RecallKit

@Test func aRecordedDayIsWrittenThroughTheTemplate() async throws {
    let fixture = try DigestFixture()
    defer { fixture.remove() }
    try fixture.addMoment("2026-12-11", hour: 9, app: "Notes", title: "Fair plan")
    try fixture.addSpeech("2026-12-11", hour: 10, text: "the stall goes by the gate")
    try fixture.addMoment("2026-12-12", hour: 9, app: "Mail", title: "Next day")
    let generator = FakeDigestGenerator(answers: [goodDigestAnswer])
    let writer = DigestWriter(
        database: fixture.database,
        folder: fixture.digests,
        generator: generator
    )

    let outcome = try await writer.write(day: "2026-12-11")

    let file = fixture.digests.fileURL(day: "2026-12-11")
    #expect(outcome == .written(file))
    let expected =
        DigestMarkdown.render(try DigestParser.sections(from: goodDigestAnswer, day: "2026-12-11"))
        + "\n" + DigestWriter.note + "\n"
    #expect(try fixture.text(of: "2026-12-11") == expected)
    let sealed = try Data(contentsOf: file)
    #expect(sealed.prefix(4) == Data("RCLM".utf8))
    #expect(sealed.range(of: Data("garden fair".utf8)) == nil)
    let prompt = try #require(await generator.prompts.first)
    #expect(prompt.user.contains("09:00\n- Notes: Fair plan"))
    #expect(prompt.user.contains("- Said by Sam: the stall goes by the gate"))
    #expect(!prompt.user.contains("Next day"))
    #expect(!prompt.user.contains("made up text"))
    #expect(prompt.grammar != nil)
}

@Test func theFileIsOwnerOnlyInAnOwnerOnlyFolder() async throws {
    let fixture = try DigestFixture()
    defer { fixture.remove() }
    try fixture.addMoment("2026-12-11", hour: 9)
    let writer = DigestWriter(
        database: fixture.database,
        folder: fixture.digests,
        generator: FakeDigestGenerator(answers: [goodDigestAnswer])
    )

    _ = try await writer.write(day: "2026-12-11")

    let files = FileManager.default
    let file = try files.attributesOfItem(
        atPath: fixture.digests.fileURL(day: "2026-12-11").path
    )
    let folder = try files.attributesOfItem(atPath: fixture.digests.url.path)
    #expect((file[.posixPermissions] as? NSNumber)?.intValue == 0o600)
    #expect((folder[.posixPermissions] as? NSNumber)?.intValue == 0o700)
    let leftovers = try files.contentsOfDirectory(atPath: fixture.digests.url.path)
    #expect(leftovers == ["2026-12-11.md.enc"])
}

@Test func aDayWithNothingRecordedWritesNothingAndAsksNoModel() async throws {
    let fixture = try DigestFixture()
    defer { fixture.remove() }
    try fixture.addMoment("2026-12-12", hour: 9)
    let generator = FakeDigestGenerator(answers: [goodDigestAnswer])
    let writer = DigestWriter(
        database: fixture.database,
        folder: fixture.digests,
        generator: generator
    )

    let outcome = try await writer.write(day: "2026-12-11")

    #expect(outcome == .nothingRecorded)
    #expect(await generator.prompts.isEmpty)
    #expect(!fixture.digests.exists(day: "2026-12-11"))
}

@Test func anExistingFileIsKeptUnlessForced() async throws {
    let fixture = try DigestFixture()
    defer { fixture.remove() }
    try fixture.addMoment("2026-12-11", hour: 9)
    try fixture.digests.write("# Old digest", day: "2026-12-11")
    let generator = FakeDigestGenerator(answers: [goodDigestAnswer])
    let writer = DigestWriter(
        database: fixture.database,
        folder: fixture.digests,
        generator: generator
    )
    let file = fixture.digests.fileURL(day: "2026-12-11")

    let kept = try await writer.write(day: "2026-12-11")
    #expect(kept == .alreadyWritten(file))
    #expect(try fixture.text(of: "2026-12-11") == "# Old digest")
    #expect(await generator.prompts.isEmpty)

    let forced = try await writer.write(day: "2026-12-11", force: true)
    #expect(forced == .written(file))
    #expect(try fixture.text(of: "2026-12-11")?.hasPrefix("# Digest for 2026-12-11") == true)
}

@Test func junkFromTheModelLeavesNoFileAndKeepsTheOldOne() async throws {
    let fixture = try DigestFixture()
    defer { fixture.remove() }
    try fixture.addMoment("2026-12-11", hour: 9)
    try fixture.digests.write("# Old digest", day: "2026-12-11")
    let writer = DigestWriter(
        database: fixture.database,
        folder: fixture.digests,
        generator: FakeDigestGenerator(answers: ["Sorry, I cannot help."])
    )

    await #expect(throws: DigestFailure.unreadableAnswer("it was not JSON")) {
        try await writer.write(day: "2026-12-11", force: true)
    }
    #expect(try fixture.text(of: "2026-12-11") == "# Old digest")
}

@Test func anAnswerCutOffAtTheTokenLimitSaysSo() async throws {
    let fixture = try DigestFixture()
    defer { fixture.remove() }
    try fixture.addMoment("2026-12-11", hour: 9)
    let generator = FakeDigestGenerator(answers: [#"{"summary": "Planned the"#])
    await generator.setStoppedAtLimit()
    let writer = DigestWriter(
        database: fixture.database,
        folder: fixture.digests,
        generator: generator
    )

    await #expect(throws: DigestFailure.answerCutOff) {
        try await writer.write(day: "2026-12-11")
    }
    #expect(!fixture.digests.exists(day: "2026-12-11"))
}

@Test func aBadDayNameIsRefused() async throws {
    let fixture = try DigestFixture()
    defer { fixture.remove() }
    let writer = DigestWriter(
        database: fixture.database,
        folder: fixture.digests,
        generator: FakeDigestGenerator(answers: [])
    )

    await #expect(throws: DigestFailure.notADay("2026-02-30")) {
        try await writer.write(day: "2026-02-30")
    }
}

extension FakeDigestGenerator {
    func setStoppedAtLimit() {
        stoppedAtLimit = true
    }
}

@Test func aPlainCopyIsWrittenOnlyWhenTheFolderIsSet() async throws {
    let fixture = try DigestFixture(plainCopies: true)
    defer { fixture.remove() }
    try fixture.addMoment("2026-12-11", hour: 9)
    let writer = DigestWriter(
        database: fixture.database,
        folder: fixture.digests,
        generator: FakeDigestGenerator(answers: [goodDigestAnswer])
    )

    _ = try await writer.write(day: "2026-12-11")

    let plain = try #require(fixture.digests.plainURL(day: "2026-12-11"))
    #expect(try String(contentsOf: plain, encoding: .utf8) == fixture.text(of: "2026-12-11"))
    let mode = try FileManager.default.attributesOfItem(atPath: plain.path)[.posixPermissions]
    #expect((mode as? NSNumber)?.intValue == 0o600)
    let noCopy = try DigestFixture()
    defer { noCopy.remove() }
    #expect(noCopy.digests.plainURL(day: "2026-12-11") == nil)
}

@Test func aDayDeletedWhileTheModelRunsGetsNoFileAndKeepsItsMark() async throws {
    for outside in [false, true] {
        let fixture = try DigestFixture()
        defer { fixture.remove() }
        try fixture.addMoment("2026-12-11", hour: 9)
        let generator = FakeDigestGenerator(answers: [goodDigestAnswer])
        await generator.setBlocks()
        let job = fixture.job(generator)
        let run = Task { await job.run(now: DigestFixture.date("2026-12-12", hour: 4)) }
        await generator.waitForCall()

        if outside {
            try DigestStateFile.update(in: fixture.folder) { $0.deleted(days: ["2026-12-11"]) }
        } else {
            _ = try fixture.deleter.delete(
                from: DigestFixture.date("2026-12-11", hour: 9),
                to: DigestFixture.date("2026-12-11", hour: 10),
                now: DigestFixture.date("2026-12-12", hour: 4)
            )
        }
        await generator.release()
        let report = await run.value

        #expect(report.dropped == ["2026-12-11"])
        #expect(!fixture.digests.exists(day: "2026-12-11"))
        #expect(try DigestStateFile.read(in: fixture.folder).isDeleted("2026-12-11"))
    }
}

@Test(arguments: [false, true])
func aForcedDigestCannotUndoANewerDeletion(alreadyDeleted: Bool) async throws {
    let fixture = try DigestFixture(plainCopies: true)
    defer { fixture.remove() }
    let day = "2026-12-11"
    try fixture.addMoment(day, hour: 9)
    if alreadyDeleted {
        try DigestStateFile.update(in: fixture.folder) { $0.deleted(days: [day]) }
    }
    let generator = FakeDigestGenerator(answers: [goodDigestAnswer])
    await generator.setBlocks()
    let writer = DigestWriter(
        database: fixture.database,
        folder: fixture.digests,
        generator: generator
    )
    let run = Task { try await writer.write(day: day, force: true, byHand: true) }
    await generator.waitForCall()
    let report = try fixture.deleter.delete(
        from: DigestFixture.date(day, hour: 9),
        to: DigestFixture.date(day, hour: 10),
        now: DigestFixture.date("2026-12-12", hour: 4)
    )
    await generator.release()
    #expect(report.fileErrors.isEmpty)
    await #expect(throws: DigestFailure.deletedMeanwhile(day)) { try await run.value }
    #expect(!fixture.digests.exists(day: day))
    let plain = try #require(fixture.digests.plainURL(day: day))
    #expect(!FileManager.default.fileExists(atPath: plain.path))
    #expect(try DigestStateFile.read(in: fixture.folder).isDeleted(day))
}

@Test func writingADeletedDayByHandNeedsForce() async throws {
    let fixture = try DigestFixture()
    defer { fixture.remove() }
    try fixture.addMoment("2026-12-11", hour: 9)
    try DigestStateFile.update(in: fixture.folder) { $0.deleted(days: ["2026-12-11"]) }
    let writer = DigestWriter(
        database: fixture.database,
        folder: fixture.digests,
        generator: FakeDigestGenerator(answers: [goodDigestAnswer, goodDigestAnswer])
    )

    await #expect(throws: DigestFailure.dayDeleted("2026-12-11")) {
        try await writer.write(day: "2026-12-11")
    }
    _ = try await writer.write(day: "2026-12-11", force: true, byHand: true)

    #expect(fixture.digests.exists(day: "2026-12-11"))
    #expect(try !DigestStateFile.read(in: fixture.folder).isDeleted("2026-12-11"))
}

@Test func aWriteFromTheJobNeverClearsADeleteMark() {
    var state = DigestState()
    state.deleted(days: ["2026-12-11"])

    state.written(day: "2026-12-11", at: .now)

    #expect(state.isDeleted("2026-12-11"))
}

@Test func aStopBeforeTheModelRunsAsksNoModel() async throws {
    let fixture = try DigestFixture()
    defer { fixture.remove() }
    try fixture.addMoment("2026-12-11", hour: 9)
    let generator = FakeDigestGenerator(answers: [goodDigestAnswer])
    let writer = DigestWriter(
        database: fixture.database,
        folder: fixture.digests,
        generator: generator
    )

    await #expect(throws: DigestFailure.stopped) {
        try await writer.write(day: "2026-12-11", shouldStop: { true })
    }
    #expect(await generator.prompts.isEmpty)
}

@Test func aDayWrittenBeforeItEndedIsWrittenAgainAtNight() async throws {
    let fixture = try DigestFixture()
    defer { fixture.remove() }
    try fixture.addMoment("2026-12-11", hour: 9)
    let generator = FakeDigestGenerator(answers: [goodDigestAnswer, goodDigestAnswer])
    let writer = DigestWriter(
        database: fixture.database,
        folder: fixture.digests,
        generator: generator
    )
    _ = try await writer.write(
        day: "2026-12-11",
        force: true,
        byHand: true,
        now: DigestFixture.date("2026-12-11", hour: 12)
    )
    #expect(try DigestStateFile.read(in: fixture.folder).writtenEarly == ["2026-12-11"])

    let report = await fixture.job(generator).run(now: DigestFixture.date("2026-12-12", hour: 4))

    #expect(report.written == ["2026-12-11"])
    #expect(await generator.prompts.count == 2)
    #expect(try DigestStateFile.read(in: fixture.folder).writtenEarly.isEmpty)
}

@Test func aManualDigestStopsWhenCallModeStarts() async throws {
    let fixture = try DigestFixture()
    defer { fixture.remove() }
    let day = "2026-12-11"
    try fixture.addMoment(day, hour: 9)
    let control = RecordingControl(dataDirectory: fixture.folder)
    let generator = FakeDigestGenerator(answers: [goodDigestAnswer])
    let writer = DigestWriter(
        database: fixture.database,
        folder: fixture.digests,
        generator: generator
    )
    try control.update { $0.callMode = true }
    await #expect(throws: DigestFailure.stopped) {
        try await writer.writeFromCommand(day: day, force: true)
    }
    #expect(await generator.prompts.isEmpty)

    try control.update { $0.callMode = false }
    let running = FakeDigestGenerator(answers: [goodDigestAnswer])
    await running.setBlocks()
    let command = DigestWriter(
        database: fixture.database,
        folder: fixture.digests,
        generator: running
    )
    let run = Task { try await command.writeFromCommand(day: day, force: true) }
    await running.waitForCall()
    try control.update { $0.callMode = true }
    let deadline = ContinuousClock.now + .seconds(10)
    while await running.stops == 0, ContinuousClock.now < deadline {
        try await Task.sleep(for: .milliseconds(20))
    }
    await running.release()
    await #expect(throws: DigestFailure.stopped) { try await run.value }
    #expect(await running.stops == 1)
    #expect(!fixture.digests.exists(day: day))
}
