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

private let fakeBearerToken = "q9Xv2LmT" + "7rB4nW8kZ1pF6sJ3"
private let secretsAfterOddSpaces: [(input: String, secret: String)] = [
    ("Password:\u{00A0}hunter2", "hunter2"),
    ("Password:\u{202F}hunter2", "hunter2"),
    ("Password:\u{3000}hunter2", "hunter2"),
    ("my password is\u{202F}hunter2", "hunter2"),
    ("my password is\u{00A0}hunter2", "hunter2"),
    ("Authorization: Bearer\u{00A0}" + fakeBearerToken, fakeBearerToken),
    ("Authorization: Bearer\u{3000}" + fakeBearerToken, fakeBearerToken),
    ("app --password\u{00A0}hunter2 -v", "hunter2"),
    ("app --password\u{202F}hunter2 -v", "hunter2"),
    ("Authorization: Basic\u{00A0}dXNlcjpodW50ZXIy", "dXNlcjpodW50ZXIy"),
    ("Authorization: Basic\u{3000}dXNlcjpodW50ZXIy", "dXNlcjpodW50ZXIy"),
]

@Test(arguments: secretsAfterOddSpaces)
func masksSecretsAfterAWideOrNonBreakingSpace(input: String, secret: String) {
    let result = redactor.redact(input)
    #expect(!result.contains(secret))
    #expect(result.contains("[REDACTED:"))
}

@Test(arguments: [
    "Password:\nForgot your password?",
    "Password:\u{3000}\nForgot your password?",
])
func passwordLabelWithNothingAfterItLeavesTheNextLineAlone(text: String) {
    #expect(redactor.redact(text) == text)
}

private let longPassword = String(repeating: "x", count: 100)

@Test(arguments: [
    ("password: \"\(longPassword)\"", "password: [REDACTED:password]"),
    ("password: \"hunter2\nnext line stays", "password: [REDACTED:password]\nnext line stays"),
    ("password='hunter 2", "password=[REDACTED:password]"),
    ("my password is \"hunter 2", "my password is [REDACTED:password]"),
    ("password:          hunter2", "password:          [REDACTED:password]"),
    ("DB_PASS=hunter2", "DB_PASS=[REDACTED:password]"),
    ("SMTP_PASS: hunter2", "SMTP_PASS: [REDACTED:password]"),
    ("mysqladmin --password hunter2 status", "mysqladmin --password [REDACTED:password] status"),
    ("app --db-password \"x y\" -v", "app --db-password [REDACTED:password] -v"),
    ("<password>hunter2</password>", "<password>[REDACTED:password]</password>"),
    ("<DB_PASS>hunter2</DB_PASS>", "<DB_PASS>[REDACTED:password]</DB_PASS>"),
])
func masksPasswordsInMoreFormats(input: String, expected: String) {
    #expect(redactor.redact(input) == expected)
}

@Test func masksJSONPasswordWithEscapedQuote() {
    let json = #"{"password": "abc\"def123"}"#
    #expect(redactor.redact(json) == #"{"password": [REDACTED:password]}"#)
}

@Test func masksOpenQuotedPasswordWithEscapedQuote() {
    let text = "password: \"abc\\\"def\\\"ghi\nnext line stays"
    #expect(redactor.redact(text) == "password: [REDACTED:password]\nnext line stays")
}

@Test(arguments: [
    "bypass: true",
    "compass=north",
    "first_pass: true",
    "docker login --password-stdin",
    "usage: tool --password <password>",
    "tool --password -v",
    "psql --no-password mydb",
    "ansible-playbook --ask-pass site.yml",
    "<passenger>Ada</passenger>",
])
func leavesPasswordLookalikesAlone(text: String) {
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
    (
        "curl -u 'admin:correct horse' https://api.example.com",
        "curl -u [REDACTED:password] https://api.example.com"
    ),
    (
        #"curl -u "admin:a\"b c" https://api.example.com"#,
        "curl -u [REDACTED:password] https://api.example.com"
    ),
    (#"curl -u "admin:a\"b c"#, "curl -u [REDACTED:password]"),
    ("mysql -u root -p\"correct horse\" shop", "mysql -u root -p[REDACTED:password] shop"),
])
func masksQuotedCommandPasswordsWithSpaces(input: String, expected: String) {
    #expect(redactor.redact(input) == expected)
}

@Test(arguments: [
    "mysql -h db -u root -p shop",
    "mysql -P 3306 -h db.local",
    "tar -pcf backup.tar notes/",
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

@Test func masksAPIKeyThatWrapsOntoTheNextLine() {
    let key = FakeSecrets.openAI
    let splitAt = key.index(key.startIndex, offsetBy: 24)
    let text = "export KEY=\(key[..<splitAt])\n\(key[splitAt...])\nnext words"
    #expect(redactor.redact(text) == "export KEY=[REDACTED:api-key]\nnext words")
}

@Test func urlSecretsHiddenByEscapesAreMasked() {
    let card = redactor.redactURL("https://www.google.com/search?q=4111+1111+1111+1111")
    #expect(card.contains("[REDACTED:card]"))
    #expect(!card.contains("1111"))
    let password = redactor.redactURL("https://example.com/s?q=password%3A+hunter2secret")
    #expect(password.contains("[REDACTED:password]"))
    #expect(!password.contains("hunter2secret"))
    let phrase = redactor.redactURL("https://x.com/login?pwd=my+secret+phrase")
    #expect(!phrase.contains("secret"))
}

@Test func urlsWithoutSecretsKeepTheirEscapes() {
    let url = "https://www.google.com/search?q=swift+actors%3F"
    #expect(redactor.redactURL(url) == url)
}

@Test(arguments: [
    "https://www.google.com/search?q=4111+1111+1111+1111&off=100%",
    "https://www.google.com/search?q=4111+1111+1111+1111&x=%zz",
    "https://www.google.com/search?q=4111+1111+1111+1111&x=%C3",
    "https://www.google.com/search?q=4111%25201111%25201111%25201111",
])
func urlSecretsAreMaskedNextToBrokenOrDoubledEscapes(url: String) {
    #expect(!redactor.redactURL(url).contains("1111"))
}
