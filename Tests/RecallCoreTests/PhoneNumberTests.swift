import Testing

@testable import RecallCore

private let redactor = Redactor(rules: [.phoneNumber])

@Test(arguments: [
    "+1 (555) 010-0123",
    "(555) 010-0145",
    "555-010-0167",
    "+15550100189",
    "+44 555 0100 199",
    "+1\u{00A0}(555)\u{00A0}010-0123",
])
func masksPhoneNumbers(number: String) {
    #expect(redactor.redact("Messages – \(number)") == "Messages – [REDACTED:phone]")
}

@Test(arguments: [
    "Recall 1.2.3",
    "Standup 10:30 - 11:45",
    "Notes 2026-12-15",
    "Build 2026-12-15 10",
    "Server 192.168.100.200",
    "Page 12 of 340",
    "Order 1234567890123",
])
func leavesVersionsTimesAndDatesAlone(title: String) {
    #expect(redactor.redact(title) == title)
}
