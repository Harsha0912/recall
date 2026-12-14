import Foundation
import Testing

@testable import RecallCLI

@Test func uiAtReadsTheSameTimesAsSince() throws {
    let now = try #require(ISO8601DateFormatter().date(from: "2026-12-14T12:00:00Z"))
    #expect(UICommand.seconds(from: "1797240600", now: now) == 1_797_240_600)
    #expect(UICommand.seconds(from: "2026-12-14T09:30:00Z", now: now) == 1_797_240_600)
    #expect(UICommand.seconds(from: "2026-12-14T09:30:00.250Z", now: now) == 1_797_240_600)
    #expect(UICommand.seconds(from: "2h ago", now: now) == 1_797_242_400)
    #expect(UICommand.seconds(from: "2h", now: now) == 1_797_242_400)
    #expect(UICommand.seconds(from: "2026-12-14", now: now) != nil)
    #expect(UICommand.seconds(from: "14:05", now: now) != nil)
    #expect(UICommand.seconds(from: "soon", now: now) == nil)
}

@Test func uiAtRejectsAbsurdTimes() {
    #expect(UICommand.seconds(from: "1797240600000") == nil)
    #expect(UICommand.seconds(from: "1400") == nil)
    #expect(UICommand.seconds(from: "-5") == nil)
    #expect(UICommand.seconds(from: "2150-01-01") == nil)
    #expect(UICommand.seconds(from: "2150-01-01T00:00:00Z") == nil)
}

@Test func uiRejectsAnAtItCannotRead() throws {
    #expect(try UICommand.parse(["--at", "2h ago"]).at == "2h ago")
    #expect(try UICommand.parse(["--at", "1797240600"]).at == "1797240600")
    #expect(throws: (any Error).self) { try UICommand.parse(["--at", "soon"]) }
    #expect(throws: (any Error).self) { try UICommand.parse(["--at", "1797240600000"]) }
}
