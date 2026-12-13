import Foundation
import RecallCore
import RecallKit
import RecallStorage
import Testing

@Test func ageExpiryKeepsBothDigestCopiesUntilExplicitDeletion() async throws {
    let fixture = try DigestFixture(plainCopies: true)
    defer { fixture.remove() }
    let day = "2026-12-10"
    try fixture.addMoment(day, hour: 9)
    try fixture.addSpeech(day, hour: 10, text: "The stall goes by the gate.")
    let writer = DigestWriter(
        database: fixture.database,
        folder: fixture.digests,
        generator: FakeDigestGenerator(answers: [goodDigestAnswer])
    )
    _ = try await writer.write(day: day, now: DigestFixture.date("2026-12-11", hour: 4))
    let summary = try #require(try fixture.text(of: day))
    let sealed = fixture.digests.fileURL(day: day)
    let ciphertext = try Data(contentsOf: sealed)
    let plain = try #require(fixture.digests.plainURL(day: day))

    let now = DigestFixture.date("2026-12-12", hour: 12)
    let expiry = try RetentionJob(
        database: fixture.database,
        mediaFolder: MediaFolder(dataDirectory: fixture.folder),
        policy: RetentionPolicy(videoDays: 14, audioDays: 30, textDays: 1),
        mediaFiles: fixture.files
    ).run(now: now)
    #expect(expiry.fileErrors.isEmpty)
    #expect(expiry.textRecords == 2)
    #expect(try fixture.database.moments.count() == 0)
    #expect(try fixture.database.transcripts.count() == 0)
    #expect(try Data(contentsOf: sealed) == ciphertext)
    #expect(try fixture.text(of: day) == summary)
    #expect(try String(contentsOf: plain, encoding: .utf8) == summary)

    let deletion = try fixture.deleter.delete(
        from: DigestFixture.date(day, hour: 9),
        to: DigestFixture.date(day, hour: 11),
        now: now
    )
    #expect(deletion.fileErrors.isEmpty)
    #expect(deletion.digestsDeleted == [day])
    #expect(deletion.plainDigestsDeleted == [day])
    #expect(!FileManager.default.fileExists(atPath: sealed.path))
    #expect(!FileManager.default.fileExists(atPath: plain.path))
    #expect(try DigestStateFile.read(in: fixture.folder).isDeleted(day))
}

private func expireSpanningSource(_ fixture: DigestFixture, now: Date) throws {
    let report = try RetentionJob(
        database: fixture.database,
        mediaFolder: MediaFolder(dataDirectory: fixture.folder),
        policy: RetentionPolicy(videoDays: 14, audioDays: 30, textDays: 1),
        mediaFiles: fixture.files
    ).run(now: now)
    try #require(report.fileErrors.isEmpty)
    try #require(report.textRecords == 1)
    try #require(try fixture.database.transcripts.count() == 0)
    try #require(try fixture.database.moments.count() == 0)
}

@Test(arguments: ["before", "after", "moment", "outside"])
func explicitDeletionUsesTheExpiredSourcesOriginalBounds(side: String) async throws {
    let fixture = try DigestFixture(plainCopies: true)
    defer { fixture.remove() }
    let days = ["2026-12-10", "2026-12-11"]
    let midnight = DigestFixture.date(days[1], hour: 0)
    let now = DigestFixture.date("2026-12-13", hour: 12)
    if side == "moment" {
        try fixture.database.moments.insert(
            Moment(
                timestamp: midnight.addingTimeInterval(-2),
                appName: "Notes",
                bundleID: "com.example.notes",
                windowTitle: "Plan",
                text: "Review the layout.",
                source: .accessibility,
                updatedAt: midnight
            )
        )
    } else {
        try fixture.database.transcripts.insert(
            TranscriptRecord(
                stream: .mic,
                startedAt: midnight.addingTimeInterval(-0.25),
                endedAt: midnight.addingTimeInterval(0.5),
                text: "Review the layout."
            )
        )
    }
    let writer = DigestWriter(
        database: fixture.database,
        folder: fixture.digests,
        generator: FakeDigestGenerator(answers: [goodDigestAnswer, goodDigestAnswer])
    )
    for day in days {
        let outcome = try await writer.write(day: day)
        try #require(outcome == .written(fixture.digests.fileURL(day: day)))
    }
    try expireSpanningSource(fixture, now: now)
    #expect(fixture.digests.days() == days)
    let start = midnight.addingTimeInterval(side == "before" ? -0.125 : side == "outside" ? 0.5 : 0)
    let report = try fixture.deleter.delete(
        from: start,
        to: start.addingTimeInterval(0.125),
        now: now
    )
    let expected = side == "outside" ? [days[1]] : days
    #expect(report.fileErrors.isEmpty)
    #expect(report.digestsDeleted == expected)
    #expect(report.plainDigestsDeleted == expected)
    #expect(fixture.digests.days() == (side == "outside" ? [days[0]] : []))
}

@Test func deletingAnExpiredTranscriptStopsAPendingDigestForThePreviousDay() async throws {
    let fixture = try DigestFixture(plainCopies: true)
    defer { fixture.remove() }
    let day = "2026-12-10"
    let midnight = DigestFixture.date("2026-12-11", hour: 0)
    let now = DigestFixture.date("2026-12-13", hour: 12)
    try fixture.database.transcripts.insert(
        TranscriptRecord(
            stream: .mic,
            startedAt: midnight.addingTimeInterval(-2),
            endedAt: midnight.addingTimeInterval(0.5),
            text: "Review the layout."
        )
    )
    let generator = FakeDigestGenerator(answers: [goodDigestAnswer])
    await generator.setBlocks()
    let writer = DigestWriter(
        database: fixture.database,
        folder: fixture.digests,
        generator: generator
    )
    let run = Task { try await writer.write(day: day, force: true, byHand: true) }
    await generator.waitForCall()
    do {
        try expireSpanningSource(fixture, now: now)
        let report = try fixture.deleter.delete(
            from: midnight,
            to: midnight.addingTimeInterval(1),
            now: now
        )
        #expect(report.fileErrors.isEmpty)
    } catch {
        await generator.release()
        throw error
    }
    await generator.release()
    await #expect(throws: DigestFailure.deletedMeanwhile(day)) { try await run.value }
    #expect(try DigestStateFile.read(in: fixture.folder).isDeleted(day))
    #expect(!fixture.digests.exists(day: day))
    let plain = try #require(fixture.digests.plainURL(day: day))
    #expect(!FileManager.default.fileExists(atPath: plain.path))
}

@Test(arguments: ["screen", "speech", "intact"])
func catchUpOnlyReplacesAnEarlyDigestWhenItsSourcesRemain(source: String) async throws {
    let fixture = try DigestFixture(plainCopies: true)
    defer { fixture.remove() }
    let day = "2026-12-11"
    try fixture.addMoment(day, hour: source == "screen" ? 1 : 8)
    try fixture.addMoment(day, hour: 9)
    try fixture.addSpeech(day, hour: source == "speech" ? 1 : 8, text: "Check the map.")
    try fixture.addSpeech(day, hour: 9, text: "Send the map.")
    let updated = #"{"projects":[{"name":"Call","notes":["3|report"]}]}"#
    let generator = FakeDigestGenerator(answers: [goodDigestAnswer, updated])
    let writer = DigestWriter(
        database: fixture.database,
        folder: fixture.digests,
        generator: generator
    )
    _ = try await writer.write(
        day: day,
        force: true,
        byHand: true,
        now: DigestFixture.date(day, hour: 12)
    )
    let sealed = fixture.digests.fileURL(day: day)
    let original = try Data(contentsOf: sealed)
    let plain = try #require(fixture.digests.plainURL(day: day))
    let exported = try String(contentsOf: plain, encoding: .utf8)
    if source != "speech" { try fixture.addMoment(day, hour: 16, title: "Later plan") }
    if source != "screen" { try fixture.addSpeech(day, hour: 17, text: "Later call.") }
    let now = DigestFixture.date("2026-12-12", hour: 4)
    let expiry = try RetentionJob(
        database: fixture.database,
        mediaFolder: MediaFolder(dataDirectory: fixture.folder),
        policy: RetentionPolicy(videoDays: 14, audioDays: 30, textDays: 1),
        mediaFiles: fixture.files
    ).run(now: now)
    try #require(expiry.textRecords == (source == "intact" ? 0 : 1))
    let report = await fixture.job(generator).run(now: now)
    let text = try #require(try fixture.text(of: day))
    #expect(try String(contentsOf: plain, encoding: .utf8) == text)
    if source == "intact" {
        #expect(report.written == [day])
        #expect(text.contains("Sam (report) — Later call"))
        #expect(!exported.contains("Later call"))
    } else {
        #expect(report.kept == [day])
        #expect(try Data(contentsOf: sealed) == original)
        #expect(text == exported)
        #expect(await generator.prompts.count == 1)
    }
    #expect(try fixture.job(generator).dueDays(now: now).isEmpty)
}

@Test func automaticCreationPreservesTheOnlyExportAfterPartialExpiry() async throws {
    let fixture = try DigestFixture(plainCopies: true)
    defer { fixture.remove() }
    let day = "2026-12-11"
    let now = DigestFixture.date("2026-12-12", hour: 4)
    try fixture.addMoment(day, hour: 1)
    try fixture.addMoment(day, hour: 9)
    let sealed = try fixture.digests.write("Complete summary", day: day)
    let plain = try #require(fixture.digests.plainURL(day: day))
    try FileManager.default.removeItem(at: sealed)
    let expiry = try RetentionJob(
        database: fixture.database,
        mediaFolder: MediaFolder(dataDirectory: fixture.folder),
        policy: RetentionPolicy(videoDays: 14, audioDays: 30, textDays: 1),
        mediaFiles: fixture.files
    ).run(now: now)
    try #require(expiry.textRecords == 1)
    let generator = FakeDigestGenerator(answers: [goodDigestAnswer])
    let job = fixture.job(generator)
    for _ in 0..<DigestSchedule.maximumAttempts {
        let report = await job.run(now: now)
        #expect(report.failed[day]?.contains("--force") == true)
        #expect(report.kept.isEmpty)
        #expect(report.written.isEmpty)
    }
    #expect(try job.dueDays(now: now).isEmpty)
    #expect(await generator.prompts.isEmpty)
    #expect(!fixture.digests.exists(day: day))
    #expect(try String(contentsOf: plain, encoding: .utf8) == "Complete summary")
    let writer = DigestWriter(
        database: fixture.database,
        folder: fixture.digests,
        generator: generator
    )
    let result = try await writer.write(day: day, force: true, byHand: true, now: now)
    #expect(result == .written(sealed))
    let text = try #require(try fixture.text(of: day))
    #expect(text.contains("09:00 hour · 1 screen moment"))
    #expect(!text.contains("01:00 hour"))
    #expect(try String(contentsOf: plain, encoding: .utf8) == text)
}
