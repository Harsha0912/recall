import Darwin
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
    let answer = #"{"projects":[{"name":"Speech","notes":["1|report"]}]}"#
    let generator = FakeDigestGenerator(answers: [answer])
    let writer = DigestWriter(
        database: fixture.database,
        folder: fixture.digests,
        generator: generator
    )

    let outcome = try await writer.write(day: "2026-12-11")

    let file = fixture.digests.fileURL(day: "2026-12-11")
    #expect(outcome == .written(file))
    let expected = DigestSections(
        day: "2026-12-11",
        summary: "Recorded speech from Sam. 1 screen moment across 1 app.",
        projects: [
            .init(name: "Conversation at 10:05", notes: ["Heard from Sam"]),
            .init(name: "On screen", notes: ["09:00 hour · 1 screen moment"]),
        ],
        conversations: ["Sam (report) — the stall goes by the gate"]
    )
    let markdown = DigestMarkdown.render(expected) + "\n" + DigestWriter.note + "\n"
    #expect(try fixture.text(of: "2026-12-11") == markdown)
    let sealed = try Data(contentsOf: file)
    #expect(sealed.prefix(4) == Data("RCLM".utf8))
    #expect(sealed.range(of: Data("the stall goes by the gate".utf8)) == nil)
    let prompt = try #require(await generator.prompts.first)
    #expect(!prompt.user.contains("Fair plan"))
    #expect(!prompt.user.contains("Notes"))
    #expect(prompt.user.contains("1 | 10:05 | Sam | the stall goes by the gate"))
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

    let forced = try await writer.write(day: "2026-12-11", force: true, byHand: true)
    #expect(forced == .written(file))
    #expect(try fixture.text(of: "2026-12-11")?.hasPrefix("# Digest for 2026-12-11") == true)
}

@Test func junkFromTheModelLeavesNoFileAndKeepsTheOldOne() async throws {
    let fixture = try DigestFixture()
    defer { fixture.remove() }
    try fixture.addMoment("2026-12-11", hour: 9)
    try fixture.addSpeech("2026-12-11", hour: 9, text: "Review the plan.")
    try fixture.digests.write("# Old digest", day: "2026-12-11")
    let writer = DigestWriter(
        database: fixture.database,
        folder: fixture.digests,
        generator: FakeDigestGenerator(answers: ["Sorry, I cannot help."])
    )

    await #expect(throws: DigestFailure.unreadableAnswer("it was not JSON")) {
        try await writer.write(day: "2026-12-11", force: true, byHand: true)
    }
    #expect(try fixture.text(of: "2026-12-11") == "# Old digest")
}

@Test func anAnswerCutOffAtTheTokenLimitSaysSo() async throws {
    let fixture = try DigestFixture()
    defer { fixture.remove() }
    try fixture.addMoment("2026-12-11", hour: 9)
    try fixture.addSpeech("2026-12-11", hour: 9, text: "Review the plan.")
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
        try fixture.addSpeech("2026-12-11", hour: 9, text: "Review the plan.")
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
    try fixture.addSpeech(day, hour: 9, text: "Review the plan.")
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
    try fixture.addSpeech("2026-12-11", hour: 9, text: "Review the plan.")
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
    try fixture.addSpeech("2026-12-11", hour: 9, text: "Review the plan.")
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
    let names = try FileManager.default.contentsOfDirectory(atPath: fixture.digests.url.path)
    #expect(names == ["2026-12-11.md.enc"])
}

@Test func aManualDigestStopsWhenCallModeStarts() async throws {
    let fixture = try DigestFixture()
    defer { fixture.remove() }
    let day = "2026-12-11"
    try fixture.addMoment(day, hour: 9)
    try fixture.addSpeech(day, hour: 9, text: "Review the plan.")
    let control = RecordingControl(dataDirectory: fixture.folder)
    let generator = FakeDigestGenerator(answers: [goodDigestAnswer])
    let watch = try #require(DatabaseFileWatch(dataDirectory: fixture.folder))
    let writer = DigestWriter(
        database: fixture.database,
        folder: fixture.digests,
        generator: generator
    )
    try control.update { $0.callMode = true }
    await #expect(throws: DigestFailure.stopped) {
        try await writer.writeFromCommand(day: day, force: true, databaseWatch: watch)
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
    let run = Task {
        try await command.writeFromCommand(day: day, force: true, databaseWatch: watch)
    }
    await running.waitForCall()
    try control.update { $0.callMode = true }
    let deadline = ContinuousClock.now + .seconds(10)
    while await running.stops == 0, ContinuousClock.now < deadline {
        try await Task.sleep(for: .milliseconds(20))
    }
    try control.update { $0.callMode = false }
    await running.release()
    await #expect(throws: DigestFailure.stopped) { try await run.value }
    #expect(await running.stops == 1)
    #expect(!fixture.digests.exists(day: day))
}

@Test(arguments: ["disabled", "removed", "redirected", "malformed", "missing"])
func changingConsentDuringGenerationPreventsPublication(change: String) async throws {
    let fixture = try DigestFixture(plainCopies: true)
    defer { fixture.remove() }
    let day = "2026-12-11"
    try fixture.addMoment(day, hour: 9)
    try fixture.addSpeech(day, hour: 9, text: "Review the plan.")
    let generator = FakeDigestGenerator(answers: [goodDigestAnswer])
    await generator.setBlocks()
    let watch = try #require(DatabaseFileWatch(dataDirectory: fixture.folder))
    let writer = DigestWriter(
        database: fixture.database,
        folder: fixture.digests,
        generator: generator
    )
    let run = Task {
        try await writer.writeFromCommand(day: day, force: true, databaseWatch: watch)
    }
    await generator.waitForCall()
    let file = ConfigFile.url(in: fixture.folder)
    let other = fixture.folder.appendingPathComponent("other")
    let original = try #require(fixture.plainFolder)
    switch change {
    case "missing": try FileManager.default.removeItem(at: file)
    case "malformed": try Data("{".utf8).write(to: file)
    case "removed": try Data(#"{"digest":{"enabled":true}}"#.utf8).write(to: file)
    default:
        let path = change == "redirected" ? other.path : original.path
        let settings: [String: Any] = ["enabled": change != "disabled", "plainTextFolder": path]
        try JSONSerialization.data(withJSONObject: ["digest": settings]).write(to: file)
    }
    await generator.release()
    await #expect(throws: (any Error).self) { try await run.value }
    #expect(!fixture.digests.exists(day: day))
    #expect(!FileManager.default.fileExists(atPath: original.path))
    #expect(!FileManager.default.fileExists(atPath: other.path))
}

@Test func aStatusFailureAfterPublicationReportsBothCopies() async throws {
    let fixture = try DigestFixture(plainCopies: true)
    defer { fixture.remove() }
    let day = "2026-12-11"
    try fixture.addMoment(day, hour: 9)
    let folder = DigestFolder(
        dataDirectory: fixture.folder,
        calendar: digestCalendar,
        files: LazyMediaFiles {
            let status = DigestStateFile.url(in: fixture.folder)
            try FileManager.default.removeItem(at: status)
            try FileManager.default.createDirectory(at: status, withIntermediateDirectories: false)
            return try fixture.files.store()
        },
        plainFolder: fixture.plainFolder
    )
    let writer = DigestWriter(
        database: fixture.database,
        folder: folder,
        generator: FakeDigestGenerator(answers: [goodDigestAnswer])
    )
    do {
        _ = try await writer.write(day: day)
        Issue.record("Expected status failure")
    } catch DigestFailure.publishedWithoutStatus(let plain, _) {
        #expect(plain)
    }
    let plain = try #require(folder.plainURL(day: day))
    let bytes = try Data(contentsOf: folder.fileURL(day: day))
    let decrypted = try fixture.files.store().opened(bytes)
    #expect(try Data(contentsOf: plain) == decrypted)
    #expect(throws: DigestFailure.self) { try folder.read(day: day) }
}

@Test func turningOffAScheduledEncryptedDigestStopsPublication() async throws {
    let fixture = try DigestFixture()
    defer { fixture.remove() }
    let day = "2026-12-11"
    let midday = try #require(DigestDay.interval(of: day)?.start).addingTimeInterval(12 * 3600)
    try fixture.addMoment(
        DigestDay.name(of: midday, in: digestCalendar),
        hour: digestCalendar.component(.hour, from: midday)
    )
    try fixture.addSpeech(
        DigestDay.name(of: midday, in: digestCalendar),
        hour: digestCalendar.component(.hour, from: midday),
        text: "Review the plan."
    )
    let file = ConfigFile.url(in: fixture.folder)
    try Data(#"{"digest":{"enabled":true}}"#.utf8).write(to: file)
    let setup = DigestSetup(
        settings: try ConfigFile.load(dataDirectory: fixture.folder).digest,
        tier: .heavy,
        folder: .init(root: fixture.folder),
        worker: nil
    )
    let generator = FakeDigestGenerator(answers: [goodDigestAnswer])
    await generator.setBlocks()
    let writer = DigestWriter(
        database: fixture.database,
        folder: setup.digestFolder(dataDirectory: fixture.folder, files: fixture.files),
        generator: generator
    )
    let run = Task { try await writer.write(day: day) }
    await generator.waitForCall()
    try Data(#"{"digest":{"enabled":false}}"#.utf8).write(to: file)
    await generator.release()
    await #expect(throws: DigestFailure.settingsChanged) { try await run.value }
    #expect(!fixture.digests.exists(day: day))
}

@Test func aRevokedExportStopsBeforeTheModelStarts() async throws {
    let fixture = try DigestFixture(plainCopies: true)
    defer { fixture.remove() }
    let day = "2026-12-11"
    try fixture.addMoment(day, hour: 9)
    try fixture.addSpeech(day, hour: 9, text: "Review the plan.")
    let generator = FakeDigestGenerator(answers: [goodDigestAnswer])
    let watch = try #require(DatabaseFileWatch(dataDirectory: fixture.folder))
    let writer = DigestWriter(
        database: fixture.database,
        folder: fixture.digests,
        generator: generator
    )
    try Data("{}".utf8).write(to: ConfigFile.url(in: fixture.folder))
    await #expect(throws: DigestFailure.settingsChanged) {
        try await writer.writeFromCommand(day: day, force: true, databaseWatch: watch)
    }
    #expect(await generator.prompts.isEmpty)
    #expect(!fixture.digests.exists(day: day))
}

@Test(arguments: [true, false])
func stoppingOrDisablingDuringKeyLookupPreservesBothPreviousCopies(stop: Bool) async throws {
    let fixture = try DigestFixture(plainCopies: true)
    defer { fixture.remove() }
    let day = "2026-12-11"
    try fixture.addMoment(day, hour: 12)
    try fixture.digests.write("previous", day: day)
    let stopped = StopFlag()
    let folder = DigestFolder(
        dataDirectory: fixture.folder,
        calendar: digestCalendar,
        files: LazyMediaFiles {
            if stop {
                stopped.set()
            } else {
                try Data("{}".utf8).write(to: ConfigFile.url(in: fixture.folder))
            }
            return try fixture.files.store()
        },
        plainFolder: fixture.plainFolder
    )
    let writer = DigestWriter(
        database: fixture.database,
        folder: folder,
        generator: FakeDigestGenerator(answers: [goodDigestAnswer])
    )
    let failure: DigestFailure = stop ? .stopped : .settingsChanged
    await #expect(throws: failure) {
        try await writer.write(day: day, force: true, byHand: true, shouldStop: { stopped.isSet })
    }
    let plain = try #require(folder.plainURL(day: day))
    #expect(try folder.read(day: day) == "previous")
    #expect(try String(contentsOf: plain, encoding: .utf8) == "previous")
}

@Test(arguments: [false, true])
func aManualDigestStopsIfItsDatabaseDisappearsOrIsReplaced(replace: Bool) async throws {
    let fixture = try DigestFixture(plainCopies: true)
    defer { fixture.remove() }
    let day = "2026-12-11"
    try fixture.addMoment(day, hour: 9)
    try fixture.addSpeech(day, hour: 9, text: "Review the plan.")
    let generator = FakeDigestGenerator(answers: [goodDigestAnswer])
    await generator.setBlocks()
    let writer = DigestWriter(
        database: fixture.database,
        folder: fixture.digests,
        generator: generator
    )
    let watch = try #require(DatabaseFileWatch(dataDirectory: fixture.folder))
    let run = Task {
        try await writer.writeFromCommand(day: day, force: true, databaseWatch: watch)
    }
    await generator.waitForCall()
    let file = fixture.folder.appendingPathComponent(RecallDatabase.fileName)
    try FileManager.default.moveItem(at: file, to: file.appendingPathExtension("old"))
    if replace { try Data().write(to: file) }
    await generator.release()
    await #expect(throws: DigestFailure.stopped) { try await run.value }
    #expect(!fixture.digests.exists(day: day))
    let plain = try #require(fixture.digests.plainURL(day: day))
    #expect(!FileManager.default.fileExists(atPath: plain.path))
    #expect(try DigestStateFile.read(in: fixture.folder).pending == nil)
}

@Test func staleScheduledForceCannotReplaceADigestAfterStatusLoss() async throws {
    let fixture = try DigestFixture()
    defer { fixture.remove() }
    let day = "2026-12-11"
    try fixture.addMoment(day, hour: 9)
    try fixture.addSpeech(day, hour: 9, text: "Review the plan.")
    let generator = FakeDigestGenerator(answers: [goodDigestAnswer, goodDigestAnswer])
    let writer = DigestWriter(
        database: fixture.database,
        folder: fixture.digests,
        generator: generator
    )
    _ = try await writer.write(day: day, now: DigestFixture.date(day, hour: 12))
    let file = fixture.digests.fileURL(day: day)
    let original = try Data(contentsOf: file)
    let force = try DigestStateFile.read(in: fixture.folder).writtenEarly.contains(day)
    try #require(force)
    try FileManager.default.removeItem(at: DigestStateFile.url(in: fixture.folder))
    let outcome = try await writer.write(day: day, force: force)
    #expect(outcome == .alreadyWritten(file))
    #expect(try Data(contentsOf: file) == original)
    #expect(await generator.prompts.count == 1)
}

@Test(arguments: ["replacement", "arrival", "lost proof", "copied file", "in place"])
func scheduledGenerationPreservesTheCurrentDigest(change: String) async throws {
    let fixture = try DigestFixture(plainCopies: true)
    defer { fixture.remove() }
    let day = "2026-12-11"
    try fixture.addMoment(day, hour: 9)
    try fixture.addSpeech(day, hour: 9, text: "Review the plan.")
    let generator = FakeDigestGenerator(answers: [goodDigestAnswer])
    let writer = DigestWriter(
        database: fixture.database,
        folder: fixture.digests,
        generator: generator
    )
    let early = change != "arrival"
    if early {
        _ = try await writer.write(day: day, now: DigestFixture.date(day, hour: 12))
    }
    let replacement = FakeDigestGenerator(answers: [goodDigestAnswer])
    let scheduled = DigestWriter(
        database: fixture.database,
        folder: fixture.digests,
        generator: replacement
    )
    let file = fixture.digests.fileURL(day: day)
    let plain = try #require(fixture.digests.plainURL(day: day))
    await replacement.setOnGenerate {
        do {
            if change == "lost proof" {
                try DigestStateFile.update(in: fixture.folder) { $0.finishEarlyDay(day) }
            } else if change == "in place" {
                let bytes = try fixture.files.store().sealed(Data("Changed summary".utf8))
                let handle = try FileHandle(forWritingTo: file)
                try handle.truncate(atOffset: 0)
                try handle.write(contentsOf: bytes)
                try handle.close()
            } else if change == "copied file" {
                let copy = fixture.folder.appendingPathComponent("copy")
                try FileManager.default.copyItem(at: file, to: copy)
                try FileManager.default.removeItem(at: file)
                try FileManager.default.moveItem(at: copy, to: file)
            } else {
                try fixture.digests.write("Newer summary", day: day)
            }
        } catch {
            Issue.record(error)
        }
    }
    let before = try fixture.text(of: day)
    let outcome = try await scheduled.write(day: day, force: early)
    #expect(outcome == .alreadyWritten(file))
    let expected = change == "replacement" || change == "arrival" ? "Newer summary" : before
    let sealed = change == "in place" ? "Changed summary" : expected
    #expect(try fixture.text(of: day) == sealed)
    #expect(try String(contentsOf: plain, encoding: .utf8) == expected)
    #expect(await replacement.prompts.count == 1)
    #expect(try DigestStateFile.read(in: fixture.folder).pending == nil)
}

@Test(arguments: ["oversized", "symlink", "directory", "fifo"])
func unsafeDigestFilesFailReadingAndScheduledVerification(kind: String) async throws {
    let fixture = try DigestFixture()
    defer { fixture.remove() }
    let day = "2026-12-11"
    try fixture.addMoment(day, hour: 9)
    try fixture.addSpeech(day, hour: 9, text: "Review the plan.")
    let generator = FakeDigestGenerator(answers: [goodDigestAnswer, goodDigestAnswer])
    let writer = DigestWriter(
        database: fixture.database,
        folder: fixture.digests,
        generator: generator
    )
    _ = try await writer.write(day: day, now: DigestFixture.date(day, hour: 12))
    let file = fixture.digests.fileURL(day: day)
    let saved = fixture.folder.appendingPathComponent("saved")
    let manager = FileManager.default
    try manager.moveItem(at: file, to: saved)
    switch kind {
    case "oversized":
        try Data().write(to: file)
        let handle = try FileHandle(forWritingTo: file)
        try handle.truncate(atOffset: 8 * 1024 * 1024)
        try handle.close()
    case "symlink":
        try manager.createSymbolicLink(at: file, withDestinationURL: saved)
    case "directory":
        try manager.createDirectory(at: file, withIntermediateDirectories: false)
    default:
        try #require(mkfifo(file.path, 0o600) == 0)
    }
    #expect(throws: POSIXError.self) { try fixture.text(of: day) }
    await #expect(throws: POSIXError.self) {
        try await writer.write(day: day, force: true)
    }
    #expect(await generator.prompts.count == 1)
    try manager.removeItem(at: file)
    try manager.moveItem(at: saved, to: file)
    let retry = try await writer.write(day: day, force: true)
    #expect(retry == .written(file))
}

@Test(arguments: [false, true])
func scheduledPublicationPreservesADigestThatArrivesDuringExchange(racesWithRestore: Bool) throws {
    let fixture = try DigestFixture()
    defer { fixture.remove() }
    let folder = fixture.digests
    let day = "2026-12-11"
    let file = try folder.write("Early digest", day: day)
    let original = try folder.sealedFile(day: day)

    do {
        _ = try folder.write(
            "Scheduled digest",
            day: day,
            coverage: nil,
            publication: .replace(original),
            beforeSealedExchange: { exchange in
                do {
                    switch exchange {
                    case .publish:
                        try folder.write("Newer digest", day: day)
                    case .restore where racesWithRestore:
                        try folder.write("Latest digest", day: day)
                    case .restore:
                        break
                    }
                } catch {
                    Issue.record(error)
                }
            },
            shouldStop: { false }
        )
        Issue.record("Published over a digest that arrived during exchange")
    } catch is DigestFolder.TargetChanged {
        #expect(!racesWithRestore)
    } catch is DigestFolder.InterruptedExchange {
        #expect(racesWithRestore)
    }

    #expect(try fixture.text(of: day) == "Newer digest")
    folder.removeLeftovers()
    let files = try FileManager.default.contentsOfDirectory(
        at: folder.url,
        includingPropertiesForKeys: nil
    )
    let recovered = files.filter { $0.lastPathComponent != file.lastPathComponent }
    if racesWithRestore {
        let copy = try #require(recovered.first)
        #expect(recovered.count == 1)
        let bytes = try fixture.files.store().opened(Data(contentsOf: copy))
        #expect(String(decoding: bytes, as: UTF8.self) == "Latest digest")

        let removal = folder.delete(
            overlapping: DigestFixture.date(day, hour: 9),
            to: DigestFixture.date(day, hour: 10)
        )
        #expect(removal.sealed == [day])
        #expect(removal.failures.isEmpty)
        #expect(!FileManager.default.fileExists(atPath: copy.path))
        #expect(try fixture.text(of: day) == nil)
    } else {
        #expect(recovered.isEmpty)
    }
}

@Test(arguments: [false, true])
func aMissingEarlyDigestIsNeverReportedAsKept(duringGeneration: Bool) async throws {
    let fixture = try DigestFixture()
    defer { fixture.remove() }
    let day = "2026-12-11"
    try fixture.addMoment(day, hour: 9)
    try fixture.addSpeech(day, hour: 9, text: "Review the plan.")
    let generator = FakeDigestGenerator(answers: [goodDigestAnswer, goodDigestAnswer])
    let writer = DigestWriter(
        database: fixture.database,
        folder: fixture.digests,
        generator: generator
    )
    _ = try await writer.write(day: day, now: DigestFixture.date(day, hour: 12))
    let file = fixture.digests.fileURL(day: day)
    if duringGeneration {
        await generator.setOnGenerate {
            do {
                try FileManager.default.removeItem(at: file)
            } catch {
                Issue.record(error)
            }
        }
    } else {
        try FileManager.default.removeItem(at: file)
    }
    let job = fixture.job(generator)
    let now = DigestFixture.date("2026-12-12", hour: 4)
    for _ in 0..<DigestSchedule.maximumAttempts {
        let report = await job.run(now: now)
        #expect(report.failed[day] == DigestFailure.missingSealedDigest(day).description)
        #expect(report.kept.isEmpty)
        #expect(report.written.isEmpty)
        #expect(!fixture.digests.exists(day: day))
        #expect(try DigestStateFile.read(in: fixture.folder).pending == nil)
    }
    #expect(try job.dueDays(now: now).isEmpty)
    #expect(await generator.prompts.count == (duringGeneration ? 2 : 1))
}

@Test func automaticCreationCannotRewriteAnExportThatArrivesDuringGeneration() async throws {
    let fixture = try DigestFixture(plainCopies: true)
    defer { fixture.remove() }
    let day = "2026-12-11"
    try fixture.addMoment(day, hour: 9)
    try fixture.addSpeech(day, hour: 9, text: "Review the plan.")
    let generator = FakeDigestGenerator(answers: [goodDigestAnswer])
    let plain = try #require(fixture.digests.plainURL(day: day))
    await generator.setOnGenerate {
        do {
            let file = try fixture.digests.write("Keep this copy", day: day)
            try FileManager.default.removeItem(at: file)
        } catch {
            Issue.record(error)
        }
    }
    let writer = DigestWriter(
        database: fixture.database,
        folder: fixture.digests,
        generator: generator
    )
    await #expect(throws: DigestFailure.missingSealedDigest(day)) {
        try await writer.write(day: day)
    }
    #expect(!fixture.digests.exists(day: day))
    #expect(try String(contentsOf: plain, encoding: .utf8) == "Keep this copy")
    #expect(await generator.prompts.count == 1)
}

@Test func anOwnedExportArrivingAtTheFinalRenameSurvivesAnAutomaticCreate() throws {
    let fixture = try DigestFixture(plainCopies: true)
    defer { fixture.remove() }
    let folder = fixture.digests
    let day = "2026-12-11"
    let sealed = try folder.write("Keep this copy", day: day)
    let plain = try #require(folder.plainURL(day: day))
    let saved = fixture.folder.appendingPathComponent("saved")
    let manager = FileManager.default
    try manager.moveItem(at: plain, to: saved)
    try manager.removeItem(at: sealed)
    do {
        _ = try folder.write(
            "Incomplete summary",
            day: day,
            coverage: nil,
            publication: .create,
            shouldStop: {
                do {
                    let names = try manager.contentsOfDirectory(
                        atPath: plain.deletingLastPathComponent().path
                    )
                    if names.contains(where: { $0.hasSuffix(".partial") }),
                        manager.fileExists(atPath: saved.path)
                    {
                        try manager.moveItem(at: saved, to: plain)
                    }
                } catch {
                    Issue.record(error)
                }
                return false
            }
        )
        Issue.record("Expected an export conflict")
    } catch DigestFailure.exportFailed {
    }
    #expect(try fixture.text(of: day) == "Incomplete summary")
    #expect(try String(contentsOf: plain, encoding: .utf8) == "Keep this copy")
}
