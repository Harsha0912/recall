import Testing

@testable import RecallCore

private let redactor = Redactor()

/// Card numbers the way people and web pages really write them.
@Test(arguments: [
    ("4242.4242.4242.4242", "[REDACTED:card]"),
    ("4242\u{00A0}4242\u{00A0}4242\u{00A0}4242", "[REDACTED:card]"),
    ("4242  4242  4242  4242", "[REDACTED:card]"),
    ("4242 - 4242 - 4242 - 4242", "[REDACTED:card]"),
    ("card4242424242424242", "card[REDACTED:card]"),
    ("4242424242424242exp", "[REDACTED:card]exp"),
    // A checkout form with four boxes. The text walker joins fields with newlines.
    ("Card number\n4242\n4242\n4242\n4242\nExpiry", "Card number\n[REDACTED:card]\nExpiry"),
    ("amex 3782 822463 10005", "amex [REDACTED:card]"),
    ("pay 4242 4242 4242 4242 123 cvc", "pay [REDACTED:card] 123 cvc"),
    ("4242 4242 4242 4242 12/28", "[REDACTED:card] 12/28"),
])
func masksCardNumbersInRealFormats(input: String, expected: String) {
    #expect(redactor.redact(input) == expected)
}

@Test(arguments: [
    "call +1 415-555-0123 or 415-555-0199",  // phone numbers
    "Meeting 2026-11-28 14:30:05.123",  // date and timestamp
    "id 123e4567-e89b-12d3-a456-426614174000",  // UUID
    "commit 3f2a9c1e5b7d4a6f8e0c2b4d6f8a0c2e4b6d8f0a",  // git SHA
    "years 2021 2022 2023 2024",  // a row of years
    "order 4111 1111 1111 1112 shipped",  // fails Luhn
])
func leavesNumbersThatAreNotCardsAlone(text: String) {
    #expect(redactor.redact(text) == text)
}

/// A long column of numbers, such as a spreadsheet read one cell per line.
/// No 13 to 19 digit stretch of it passes the Luhn check, so nothing is masked.
@Test func leavesLongNewlineSeparatedNumbersThatFailLuhnAlone() {
    let column = ["4000", "1234", "5678", "9012", "3456", "7890", "4321", "8765"]
    let text = column.joined(separator: "\n")
    #expect(redactor.redact(text) == text)
}
