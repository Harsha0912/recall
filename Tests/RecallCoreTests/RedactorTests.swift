import Foundation
import Testing

@testable import RecallCore

enum FakeSecrets {
    static let body36 = "Ab3dE5gH7jK9mN1pQ3sT5vW7yZ9bC1dE3fG5"
    static let gitHub = "gh" + "p_" + body36
    static let gitHubFineGrained = "github" + "_pat_" + "11ABCDEFG0" + body36
    static let openAI = "s" + "k-proj-" + body36
    static let anthropic = "s" + "k-ant-api03-" + body36
    static let aws = "AK" + "IA" + "Z7Q4X2W9R5T1Y8U3"
    static let google = "AI" + "za" + "Sy" + "B1c2D3e4F5g6H7i8J9k0L1m2N3o4P5q6R"
    static let slack = "xo" + "xb-" + "1234567890-0987654321-" + "AbCdEfGhIjKlMnOp"
    static let huggingFace = "h" + "f_" + "AbCdEfGhIjKlMnOpQrStUvWxYz123456"
    static let stripe = "sk" + "_live_" + "51AbCdEfGhIjKlMnOpQrSt"
    static let sendGrid = "S" + "G." + "AbCdEfGhIjKlMnOpQrSt-_" + "." + body36 + "x1Y2z3W"
    static let npm = "np" + "m_" + body36
    static let jwt =
        "ey" + "JhbGciOiJIUzI1NiJ9" + "." + "ey" + "JzdWIiOiIxMjM0NTY3ODkwIn0" + "."
        + "dozjgNryP4J3jVmNHl0w5N_XgL0n3I9PlFUP0THsR8U"
    static let randomValue = "q9Xv2LmT7rB4nW8kZ1pF6sJ3"
    static let pemBody = "MIIEvQIBADANBgkqhkiG9w0BAQEFAASCBKcwggSjAgEAAoIBAQC7"
    static let pemBegin = "-----BEGIN " + "RSA PRIVATE KEY-----"
    static let pemEnd = "-----END " + "RSA PRIVATE KEY-----"
}

private let redactor = Redactor()

@Test(arguments: [
    ("card 4111 1111 1111 1111 exp", "card [REDACTED:card] exp"),
    ("card 4111-1111-1111-1111.", "card [REDACTED:card]."),
    ("amex 378282246310005", "amex [REDACTED:card]"),
])
func masksLuhnValidCardNumbers(input: String, expected: String) {
    #expect(redactor.redact(input) == expected)
}

@Test(arguments: [
    ("password is 4111 1111 1111 1111", "password is [REDACTED:password]"),
    ("app --password 4111 1111 1111 1111 -v", "app --password [REDACTED:password] -v"),
    ("my password is 4815 1623 2342", "my password is [REDACTED:password]"),
])
func masksEveryGroupOfANumberAfterAPasswordCue(input: String, expected: String) {
    #expect(redactor.redact(input) == expected)
}

@Test(arguments: [
    FakeSecrets.gitHub, FakeSecrets.gitHubFineGrained, FakeSecrets.openAI,
    FakeSecrets.anthropic, FakeSecrets.aws, FakeSecrets.google, FakeSecrets.slack,
    FakeSecrets.huggingFace, FakeSecrets.stripe, FakeSecrets.sendGrid, FakeSecrets.npm,
])
func masksPrefixedAPIKeys(key: String) {
    #expect(redactor.redact("my key is \(key) ok") == "my key is [REDACTED:api-key] ok")
}

@Test(arguments: ["\u{200B}", "\u{2060}", "\u{FEFF}", "\u{00AD}"])
func masksAWSAndNpmKeysFollowedByAnInvisibleCharacter(mark: String) {
    for key in [FakeSecrets.aws, FakeSecrets.npm] {
        #expect(redactor.redact(key + mark) == "[REDACTED:api-key]" + mark)
    }
}

@Test(arguments: [
    "run npm_install first",
    "the SG.short note",
    "npm_" + "tooShort123",
    "npm_package_name",
    "npm_config_registry",
    FakeSecrets.npm + "X",
    FakeSecrets.sendGrid + "X",
])
func keepsTextThatOnlyLooksLikeSendGridOrNpmKeys(text: String) {
    #expect(redactor.redact(text) == text)
}

@Test func masksJSONWebTokens() {
    #expect(redactor.redact("jwt \(FakeSecrets.jwt) end") == "jwt [REDACTED:token] end")
}

@Test func masksBearerTokensButKeepsTheWordBearer() {
    let text = "Authorization: Bearer abc123DEF456ghi789JKL"
    #expect(redactor.redact(text) == "Authorization: Bearer [REDACTED:token]")
}

@Test(arguments: [
    "api_key = \(FakeSecrets.randomValue)",
    "\"client_secret\": \"\(FakeSecrets.randomValue)\"",
    "TOKEN=\(FakeSecrets.randomValue)",
])
func masksRandomLookingKeyAssignments(line: String) {
    let result = redactor.redact(line)
    #expect(result.contains("[REDACTED:api-key]"))
    #expect(!result.contains(FakeSecrets.randomValue))
}

@Test func keepsKeyAssignmentsWhoseValueIsNotRandom() {
    let line = "sort_key = created_at_then_updated_at"
    #expect(redactor.redact(line) == line)
}

@Test func masksWholePrivateKeyBlocks() {
    let key = "\(FakeSecrets.pemBegin)\n\(FakeSecrets.pemBody)\n\(FakeSecrets.pemEnd)"
    let text = "before\n\(key)\nafter"
    #expect(redactor.redact(text) == "before\n[REDACTED:private-key]\nafter")
}

@Test func masksPrivateKeyBlocksWithNoEndLine() {
    let text = "before\n\(FakeSecrets.pemBegin)\n\(FakeSecrets.pemBody)\n\(FakeSecrets.pemBody)"
    #expect(redactor.redact(text) == "before\n[REDACTED:private-key]")
}

@Test(arguments: [
    ("password: hunter2", "password: [REDACTED:password]"),
    ("DB_PASSWD=\"correct horse\"", "DB_PASSWD=[REDACTED:password]"),
    ("pwd = s3cret!, next", "pwd = [REDACTED:password], next"),
    ("Passphrase: tr0ub4dor", "Passphrase: [REDACTED:password]"),
])
func masksPasswordAssignments(input: String, expected: String) {
    #expect(redactor.redact(input) == expected)
}

@Test func masksCredentialsInURLsButKeepsTheHost() {
    let text = "clone https://harsha:hunter2@example.com/repo.git"
    #expect(redactor.redact(text) == "clone https://[REDACTED:password]@example.com/repo.git")
}

@Test(arguments: [
    "order 4111 1111 1111 1112 shipped",
    "I forgot my password again, so I reset it.",
    "commit 3f2a9c1e5b7d4a6f8e0c2b4d6f8a0c2e4b6d8f0a",
    "id 123e4567-e89b-12d3-a456-426614174000",
    "call +1 415-555-0123 today",
    "Meeting at 2026-11-28 14:30 in room 4",
    "The quick brown fox jumps over the lazy dog.",
])
func leavesOrdinaryTextAlone(text: String) {
    #expect(redactor.redact(text) == text)
}

@Test func masksSeveralSecretsInOneText() {
    let text = """
        card 4111 1111 1111 1111
        key \(FakeSecrets.gitHub)
        password: hunter2
        """
    let expected = """
        card [REDACTED:card]
        key [REDACTED:api-key]
        password: [REDACTED:password]
        """
    #expect(redactor.redact(text) == expected)
}

@Test func redactingTwiceEqualsRedactingOnce() {
    let text = """
        https://me:pw@host.com \(FakeSecrets.jwt) Bearer abcdefghijklmnop1234
        api_key=\(FakeSecrets.randomValue) password="x y" 4111111111111111
        \(FakeSecrets.pemBegin)
        \(FakeSecrets.pemBody)
        """
    let once = redactor.redact(text)
    #expect(redactor.redact(once) == once)
}

@Test func redactsAbout100KilobytesQuickly() {
    let paragraph =
        "Ordinary notes about a meeting on 2026-11-28 with order 12345678. "
        + "Card 4111 1111 1111 1111 and key \(FakeSecrets.gitHub) appear here.\n"
    let text = String(repeating: paragraph, count: 100_000 / paragraph.utf8.count + 1)

    let start = Date()
    let result = redactor.redact(text)
    let seconds = Date().timeIntervalSince(start)

    #expect(!result.contains("4111 1111"))
    #expect(seconds < 2)
}

@Test func luhnAcceptsKnownTestCardsAndRejectsOthers() {
    #expect(SecretChecks.isCardNumber("4111111111111111"))
    #expect(SecretChecks.isCardNumber("5555 5555 5555 4444"))
    #expect(!SecretChecks.isCardNumber("4111111111111112"))
    #expect(!SecretChecks.isCardNumber("411111111111"))
}

@Test func secretsListsTheRawTextEachRuleMasked() {
    let value = "Q7mZ2pX9vL3kR8tW1yB6nC4d"
    let secrets = Redactor().secrets(in: "api_key:\n\(value)\nhello")
    #expect(secrets == [Redactor.Secret(text: value, mask: "[REDACTED:api-key]")])
}

@Test func skipsRuleWhenRequiredTextIsMissing() {
    let rule = RedactionRule(name: "Test", label: "test", regex: "abc", requiredText: "zzz")
    let redactor = Redactor(rules: [rule])

    #expect(redactor.redact("abc") == "abc")
    #expect(redactor.redact("abc zzz") == "[REDACTED:test] zzz")
}
