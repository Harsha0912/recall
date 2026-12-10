import Testing

@testable import RecallCore

private let redactor = Redactor()

/// Key types the private key rule covers but no other test names.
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

/// A parameter can follow `;` (matrix parameters) or `#` (an OAuth fragment).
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
    #expect(!SecretChecks.looksRandom("abcdefghijklmnopqrstuvwxyz"))  // no digit
    #expect(!SecretChecks.looksRandom("password1password1password1"))  // too repetitive
}
