import Testing

@testable import RecallCLI

@Test func uiAtReadsTheLinkNumberOrAnISOTime() {
    #expect(UICommand.seconds(from: "1797240600") == 1_797_240_600)
    #expect(UICommand.seconds(from: "2026-12-14T09:30:00Z") == 1_797_240_600)
    #expect(UICommand.seconds(from: "soon") == nil)
}

@Test func uiRejectsAnAtItCannotRead() throws {
    #expect(try UICommand.parse(["--at", "1797240600"]).at == "1797240600")
    #expect(throws: (any Error).self) { try UICommand.parse(["--at", "soon"]) }
}
