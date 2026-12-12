import Testing

@testable import RecallCore

private let redactor = Redactor()

@Test(arguments: [
    ("4242.4242.4242.4242", "[REDACTED:card]"),
    ("4242\u{00A0}4242\u{00A0}4242\u{00A0}4242", "[REDACTED:card]"),
    ("4242  4242  4242  4242", "[REDACTED:card]"),
    ("4242 - 4242 - 4242 - 4242", "[REDACTED:card]"),
    ("card4242424242424242", "card[REDACTED:card]"),
    ("4242424242424242exp", "[REDACTED:card]exp"),
    ("Card number\n4242\n4242\n4242\n4242\nExpiry", "Card number\n[REDACTED:card]\nExpiry"),
    ("amex 3782 822463 10005", "amex [REDACTED:card]"),
    ("pay 4242 4242 4242 4242 123 cvc", "pay [REDACTED:card] 123 cvc"),
    ("4242 4242 4242 4242 12/28", "[REDACTED:card] 12/28"),
    ("4242      4242      4242      4242", "[REDACTED:card]"),
    ("4242 \t - \t 4242 \t - \t 4242 \t - \t 4242", "[REDACTED:card]"),
    (
        "Card:    4242      4242      4242      4242    exp 12/28",
        "Card:    [REDACTED:card]    exp 12/28"
    ),
    ("4242 4242 4242 4242      123", "[REDACTED:card]      123"),
    ("mir 2200 0000 0000 0004", "mir [REDACTED:card]"),
    ("mir 2204123456789015", "mir [REDACTED:card]"),
    ("rupay 8100 1234 5678 9017", "rupay [REDACTED:card]"),
    ("rupay 8200-9988-7766-5543", "rupay [REDACTED:card]"),
    ("3782\n822463\n10005", "[REDACTED:card]"),
    ("3056\n930902\n5904", "[REDACTED:card]"),
])
func masksCardNumbersInRealFormats(input: String, expected: String) {
    #expect(redactor.redact(input) == expected)
}

private let cardsWithShortLastGroup: [(input: String, expected: String)] = [
    ("card 4242 4242 " + "4242 4241 8 exp", "card [REDACTED:card] exp"),
    ("card 4242 4242 " + "4242 4241 19 exp", "card [REDACTED:card] exp"),
    ("4242      4242      " + "4242      4242      12/28", "[REDACTED:card]      12/28"),
    ("4242      4242      " + "4242      4242      1", "[REDACTED:card]      1"),
    ("4242      4242      " + "4242      4242 1", "[REDACTED:card] 1"),
    ("5508      1126      " + "7555      7242 - 7", "[REDACTED:card] - 7"),
    ("4242      4242      " + "4242      4242      123", "[REDACTED:card]      123"),
    ("4242      4242      " + "4242      4241      8", "[REDACTED:card]"),
    (
        "4242      4242      " + "4242      4242      123      12/27",
        "[REDACTED:card]      123      12/27"
    ),
    (
        "4242      4242      " + "4242      4242      123      2027",
        "[REDACTED:card]      123      2027"
    ),
    ("123      4242      4242      " + "4242      4242", "123      [REDACTED:card]"),
    ("amex      3782      822463      " + "10005      1234", "amex      [REDACTED:card]      1234"),
]

@Test(arguments: cardsWithShortLastGroup)
func masksLongCardsWithShortLastGroup(input: String, expected: String) {
    #expect(redactor.redact(input) == expected)
}

@Test(arguments: [
    "call +1 415-555-0123 or 415-555-0199",
    "Meeting 2026-11-28 14:30:05.123",
    "id 123e4567-e89b-12d3-a456-426614174000",
    "commit 3f2a9c1e5b7d4a6f8e0c2b4d6f8a0c2e4b6d8f0a",
    "years 2021 2022 2023 2024",
    "order 4111 1111 1111 1112 shipped",
    "ref 2199 0000 0000 0007",
    "ref 2205 0000 0000 0009",
    "ref 2220 0000 0000 0000",
    "ref 8000 0000 0000 0003",
    "ref 8300 1234 5678 9015",
    "ref 7000 0000 0000 0005",
    "6964    3533    5582    2600\n2423    2002    8888    3551\n8916    3225    3491    6214",
    "2024    4111    3500    4200    5121    1880",
])
func leavesNumbersThatAreNotCardsAlone(text: String) {
    #expect(redactor.redact(text) == text)
}

@Test func leavesLongNewlineSeparatedNumbersThatFailLuhnAlone() {
    let column = ["4000", "1234", "5678", "9012", "3456", "7890", "4321", "8765"]
    let text = column.joined(separator: "\n")
    #expect(redactor.redact(text) == text)
}

private let cardsNextToOtherNumbers: [(input: String, expected: String)] = [
    ("415-555-0005\n" + "5555 5555 " + "5555 4444", "415-555-0005\n[REDACTED:card]"),
    ("415-555-0005\n" + "5555\n5555\n" + "5555\n4444", "415-555-0005\n[REDACTED:card]"),
    ("4242 4242 " + "4242 4242 002", "[REDACTED:card]"),
    ("Pay 424\n" + "2424242424242 now", "Pay [REDACTED:card] now"),
    ("4242      4242      " + "4242      4242      1234", "[REDACTED:card]      1234"),
    ("4242      4242      " + "4242      4242\n1234", "[REDACTED:card]\n1234"),
]

@Test(arguments: cardsNextToOtherNumbers)
func masksWholeCardNextToAnotherNumber(input: String, expected: String) {
    #expect(redactor.redact(input) == expected)
}

@Test(arguments: [
    "415-555-0107\n415-555-0108\n415-555-0109\n415-555-0110",
    "415 555 0114\n415 555 0115\n415 555 0116",
])
func leavesPhoneNumberListAlone(text: String) {
    #expect(redactor.redact(text) == text)
}
