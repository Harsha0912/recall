import Testing

@testable import RecallCore

private let redactor = Redactor()

@Test(arguments: ["OPENSSH", "EC"])
func masksOtherPrivateKeyTypes(type: String) {
    let block = [
        "-----BEGIN " + type + " PRIVATE KEY-----",
        FakeSecrets.body36,
        "-----END " + type + " PRIVATE KEY-----",
    ].joined(separator: "\n")
    let result = redactor.redact("before\n\(block)\nafter")
    #expect(result == "before\n[REDACTED:private-key]\nafter")
}

@Test(arguments: [
    ("#access_token=", "token"),
    (";token=", "token"),
    ("#pass=", "password"),
    (";pwd=", "password"),
])
func masksURLParametersAfterSemicolonOrHash(parameter: String, label: String) {
    let url = "https://example.com/a" + parameter
    #expect(redactor.redact(url + "abcdef123") == url + "[REDACTED:\(label)]")
}

@Test(arguments: ["--user ", "--user="])
func masksCurlLongUserFlag(flag: String) {
    let command = "curl \(flag)admin:hunter2 https://api.example.com"
    #expect(redactor.redact(command) == "curl \(flag)[REDACTED:password] https://api.example.com")
}

@Test func looksRandomNeedsLettersDigitsAndVariety() {
    #expect(SecretChecks.looksRandom(FakeSecrets.body36))
    #expect(!SecretChecks.looksRandom("abcdefghijklmnopqrstuvwxyz"))
    #expect(!SecretChecks.looksRandom("password1password1password1"))
}

@Test(arguments: [
    ("my PIN is 4815", "my PIN is [REDACTED:pin]"),
    ("My pin is 4 8 1 5.", "My pin is [REDACTED:pin]."),
    ("PIN: 4815-1623", "PIN: [REDACTED:pin]"),
    ("PIN code: 4815", "PIN code: [REDACTED:pin]"),
    ("pin number is 004815", "pin number is [REDACTED:pin]"),
    ("my PIN's 4815", "my PIN's [REDACTED:pin]"),
    ("P\u{200B}IN: 4815", "P\u{200B}IN: [REDACTED:pin]"),
    (#"{"pin": "4815"}"#, #"{"pin": "[REDACTED:pin]"}"#),
    ("SIM_PIN=4815", "SIM_PIN=[REDACTED:pin]"),
    ("my pin is four eight one five", "my pin is [REDACTED:pin]"),
    ("Security code is 123", "Security code is [REDACTED:pin]"),
    ("CVV: 123", "CVV: [REDACTED:pin]"),
    ("cvc2 = 123", "cvc2 = [REDACTED:pin]"),
    ("Card number: 1234 5678 9012 3456", "Card number: [REDACTED:card]"),
    ("card number is 4111 1111 1111 1111", "card number is [REDACTED:card]"),
])
func masksNumbersAfterAPINOrCardLabel(input: String, expected: String) {
    #expect(redactor.redact(input) == expected)
}

@Test(arguments: [
    "pin this tab",
    "Pinned 1234 items",
    "Pin: 3 tabs",
    "spin is 1234 rpm",
    "the pin is on the map",
    "security code review: done",
    "card number field",
])
func leavesPinAndCardWordsWithoutANumberAlone(text: String) {
    #expect(redactor.redact(text) == text)
}

@Test(arguments: ["pin:4815!tail", "card-number=4815!tail"])
func masksTheWholePasswordWhenItContainsANumberLabel(value: String) {
    #expect(redactor.redact("password is \(value)") == "password is [REDACTED:password]")
    #expect(redactor.redact("--password \(value)") == "--password [REDACTED:password]")
}
