import Foundation
import RecallCore
import Testing

@testable import RecallKit
@testable import RecallStorage

struct RepeatedLinesTests {
    private let now = Date(timeIntervalSince1970: 1_800_100_000)

    private func fill(_ fixture: MeaningFixture, _ line: String, from: Int = 0) throws -> [Moment] {
        try (from..<from + 10).map {
            try fixture.addMoment("\(line)\nbody \($0)", app: "Notes", minutes: Double($0))
        }
    }

    @Test func linesAreRememberedAndMatchAFreshLook() throws {
        let fixture = try MeaningFixture()
        defer { try? FileManager.default.removeItem(at: fixture.folder) }
        let shown = try fill(fixture, "File Edit View")
        let lines = RepeatedLines()

        let first = try lines.byApp(for: shown, in: fixture.database, now: now)
        let fresh = try EmbeddingIndexer.chromeByApp(for: shown, moments: fixture.database.moments)
        #expect(first == fresh)
        #expect(first.values.first == ["File Edit View"])

        _ = try fill(fixture, "Archive Go Window", from: 10)
        _ = try fill(fixture, "Archive Go Window", from: 20)
        #expect(try lines.byApp(for: shown, in: fixture.database, now: now) == first)

        let later = now.addingTimeInterval(EmbeddingIndexer.chromeLifetime)
        let renewed = try lines.byApp(for: shown, in: fixture.database, now: later)
        #expect(renewed.values.first == ["Archive Go Window"])
    }

    @Test func aDeleteForgetsEveryRememberedLine() throws {
        let fixture = try MeaningFixture()
        defer { try? FileManager.default.removeItem(at: fixture.folder) }
        let shown = try fill(fixture, "File Edit View")
        let store = fixture.database.embeddings
        for pending in try store.pendingMoments(
            model: "lines",
            settledBefore: .distantFuture,
            limit: 100
        ) {
            _ = try store.save([[1]], for: pending, model: "lines")
        }
        let lines = RepeatedLines()
        #expect(
            try lines.byApp(for: shown, in: fixture.database, now: now).values.first
                == ["File Edit View"]
        )

        _ = try fixture.database.deleteRecords(from: .distantPast, to: .distantFuture)

        #expect(try lines.byApp(for: shown, in: fixture.database, now: now).values.first == [])
    }

    @Test func anAppSeenLaterIsLookedUpBesideTheRememberedOnes() throws {
        let fixture = try MeaningFixture()
        defer { try? FileManager.default.removeItem(at: fixture.folder) }
        let notes = try fill(fixture, "File Edit View")
        let mail = try (0..<10).map {
            try fixture.addMoment("Inbox Sent\nmail \($0)", app: "Mail", minutes: Double($0))
        }
        let lines = RepeatedLines()
        _ = try lines.byApp(for: notes, in: fixture.database, now: now)

        let both = try lines.byApp(for: notes + mail, in: fixture.database, now: now)

        #expect(
            try both
                == EmbeddingIndexer.chromeByApp(
                    for: notes + mail,
                    moments: fixture.database.moments
                )
        )
        #expect(both.count == 2)
    }
}
