import Testing

@testable import RecallCore

private let redactor = Redactor()

@Test(arguments: [
    ("password: correct horse battery", "password: [REDACTED:password]"),
    ("password: hunter2\nnext line stays", "password: [REDACTED:password]\nnext line stays"),
    (
        "user: bob, password: hunter 2, port: 22",
        "user: bob, password: [REDACTED:password], port: 22"
    ),
    ("my password is hunter2", "my password is [REDACTED:password]"),
    ("The passphrase was 'tr0ub4dor 3'", "The passphrase was [REDACTED:password]"),
])
func masksPasswordsInSentencesAndLines(input: String, expected: String) {
    #expect(redactor.redact(input) == expected)
}

@Test func passwordLabelWithNothingAfterItLeavesTheNextLineAlone() {
    let text = "Password:\nForgot your password?"
    #expect(redactor.redact(text) == text)
}

@Test(arguments: [
    "pass=hunter2", "pw=abc", "password=hunter2", "token=abcdef", "code=4f9Kq2xZ",
    "sig=Zm9vYmFy", "signature=Zm9vYmFy", "X-Amz-Signature=0123456789abcdef",
    "access_token=ya29abcdef", "client_secret=GOCSPX-abcdef", "refresh_token=abcdef123",
    "id_token=abcdef123", "x-amz-security-token=abcdef123", "api_key=abcdef123", "pwd=hunter2",
])
func masksSecretsInURLQueries(parameter: String) {
    let name = parameter.split(separator: "=")[0]
    let value = parameter.split(separator: "=")[1]
    let url = "https://example.com/cb?user=bob&\(parameter)&next=home"

    let result = redactor.redact(url)

    #expect(!result.contains(value))
    #expect(result.contains("\(name)=[REDACTED:"))
    #expect(result.hasSuffix("&next=home"))
}

@Test func leavesShortTokenParametersAlone() {
    let url = "https://example.com/search?token=abc&page=2"
    #expect(redactor.redact(url) == url)
}

@Test func masksCurlUserPassword() {
    let command = "curl -u admin:hunter2 https://api.example.com/v1"
    #expect(redactor.redact(command) == "curl -u [REDACTED:password] https://api.example.com/v1")
}

@Test func masksMySQLPasswordFlag() {
    let command = "mysql -h db -u root -pS3cretPass shop"
    #expect(redactor.redact(command) == "mysql -h db -u root -p[REDACTED:password] shop")
}

@Test(arguments: [
    "mysql -h db -u root -p shop",  // -p alone asks for the password
    "mysql -P 3306 -h db.local",  // capital P is the port
    "tar -pcf backup.tar notes/",  // -p in another command
])
func leavesOtherFlagsAlone(command: String) {
    #expect(redactor.redact(command) == command)
}

@Test func masksSlackWebhookURLs() {
    let webhook = "https://hooks.slack" + ".com/services/" + "T0000000/B0000000/" + "AbCdEfGhIjKl"
    #expect(redactor.redact("post to \(webhook) now") == "post to [REDACTED:webhook] now")
}

@Test(arguments: [
    ("redis://:hunter2@cache.local:6379", "redis://[REDACTED:password]@cache.local:6379"),
    ("https://me:p@ss/w@rd@example.com/x", "https://[REDACTED:password]@example.com/x"),
])
func masksURLCredentialsWithEmptyUserOrOddPasswords(input: String, expected: String) {
    #expect(redactor.redact(input) == expected)
}

@Test func leavesPortNumbersInURLsAlone() {
    let url = "http://localhost:8080/health"
    #expect(redactor.redact(url) == url)
}

/// A long key that wrapped at the edge of a narrow terminal.
@Test func masksAPIKeyThatWrapsOntoTheNextLine() {
    let key = FakeSecrets.openAI
    let splitAt = key.index(key.startIndex, offsetBy: 24)
    let text = "export KEY=\(key[..<splitAt])\n\(key[splitAt...])\nnext words"
    #expect(redactor.redact(text) == "export KEY=[REDACTED:api-key]\nnext words")
}
