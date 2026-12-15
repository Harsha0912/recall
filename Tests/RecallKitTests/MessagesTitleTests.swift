import RecallCore
import RecallKit
import Testing

@Test func messagesTitleLeavesOtherAppsNamesAndDatesAlone() {
    let ordinary = "Taylor and 2 others, 2026-12-14"
    #expect(MessagesTitle.maskingPhones(in: ordinary, app: "Messages", bundleID: "") == ordinary)
    let ticket = "Ticket 2025550143"
    #expect(MessagesTitle.maskingPhones(in: ticket, app: "Notes", bundleID: "") == ticket)
}

@Test func meaningSearchMasksHistoricalMessagesTitleWhenThereIsNoBody() async throws {
    let fixture = try MeaningFixture()
    try fixture.addMoment("", app: "Messages", title: "Garden, 2025550143")
    try await fixture.indexEverything()
    let reply = try await fixture.service().search(SearchRequest(query: "Garden", mode: .meaning))
    let item = try #require(reply.items.first)
    guard case .screen(let moment) = item.source else {
        Issue.record("Expected a screen result")
        return
    }
    #expect(moment.windowTitle == "Garden, [REDACTED:phone]")
    #expect(!item.snippet.contains("2025550143"))
}

@Test func messagesTitleMasksEightDigitsAndInvisibleSeparators() {
    for title in ["12345678", "9123 4567", "+1 202\u{200B}555\u{200B}0143"] {
        let masked = MessagesTitle.maskingPhones(in: title, app: "Messages", bundleID: "")
        #expect(masked == "[REDACTED:phone]")
    }
}
