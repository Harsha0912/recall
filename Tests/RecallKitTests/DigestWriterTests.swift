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
    #expect(try String(contentsOf: file, encoding: .utf8) == expected)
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
    let file = try files.attributesOfItem(atPath: fixture.digests.fileURL(day: "2026-12-11").path)
    let folder = try files.attributesOfItem(atPath: fixture.digests.url.path)
    #expect((file[.posixPermissions] as? NSNumber)?.intValue == 0o600)
    #expect((folder[.posixPermissions] as? NSNumber)?.intValue == 0o700)
    let leftovers = try files.contentsOfDirectory(atPath: fixture.digests.url.path)
    #expect(leftovers == ["2026-12-11.md"])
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
    #expect(try String(contentsOf: file, encoding: .utf8) == "# Old digest")
    #expect(await generator.prompts.isEmpty)

    let forced = try await writer.write(day: "2026-12-11", force: true)
    #expect(forced == .written(file))
    #expect(try String(contentsOf: file, encoding: .utf8).hasPrefix("# Digest for 2026-12-11"))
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
    let file = fixture.digests.fileURL(day: "2026-12-11")
    #expect(try String(contentsOf: file, encoding: .utf8) == "# Old digest")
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
