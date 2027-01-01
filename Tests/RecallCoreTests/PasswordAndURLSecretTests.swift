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
    ("curl -u\u{00A0}admin:hunter2 https://api.example.com", "hunter2"),
    ("curl --user\u{3000}admin:hunter2 https://api.example.com", "hunter2"),
    ("mysql -u root\u{00A0}-phunter2 shop", "hunter2"),
    ("password\u{200B}: hunter2", "hunter2"),
    ("password\u{FEFF}: hunter2", "hunter2"),
    ("my password is\u{2060}hunter2", "hunter2"),
    ("password is: \u{200B} hunter2", "hunter2"),
    ("my password\u{200B} \u{200B} is\t\u{FEFF}\u{00A0}\u{2060} hunter2", "hunter2"),
    ("Authorization: Bearer\u{200B} " + fakeBearerToken, fakeBearerToken),
    ("app --password\u{200B} hunter2 -v", "hunter2"),
    ("Authorization:\u{200B} Basic\u{2060}dXNlcjpodW50ZXIy", "dXNlcjpodW50ZXIy"),
    ("curl -u\u{200B} admin:hunter2 https://api.example.com", "hunter2"),
    ("mysql -u root\u{200B}-phunter2 shop", "hunter2"),
    ("pass\u{200B}word: hunter2", "hunter2"),
    ("PASS\u{200B}WORD=hunter2", "hunter2"),
    ("DB_PA\u{2060}SS=hunter2", "hunter2"),
    ("my pass\u{FEFF}word is hunter2", "hunter2"),
    ("app --pass\u{200B}word hunter2 -v", "hunter2"),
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
    (
        #"curl -u "ad\"min:secret" https://x.example"#,
        "curl -u [REDACTED:password] https://x.example"
    ),
    (#"curl -u "admin\:secret" https://x"#, "curl -u [REDACTED:password] https://x"),
    (#"curl -u 'admin\:secret' https://x"#, "curl -u [REDACTED:password] https://x"),
    ("curl -u '':hunter2 https://x", "curl -u [REDACTED:password] https://x"),
    (#"curl -u "":hunter2 https://x"#, "curl -u [REDACTED:password] https://x"),
    ("curl -u 'admin':hunter2 https://x", "curl -u [REDACTED:password] https://x"),
    (#"curl -u "my user":hunter2 https://x"#, "curl -u [REDACTED:password] https://x"),
    ("curl -u 'a:b':hunter2 https://x", "curl -u [REDACTED:password] https://x"),
    ("curl -u admin:'pass word' https://x", "curl -u [REDACTED:password] https://x"),
    (#"curl -u "user":'pass word' https://x"#, "curl -u [REDACTED:password] https://x"),
    (#"curl -u 'admin':"pw x" https://x"#, "curl -u [REDACTED:password] https://x"),
    (#"curl -u 'a'"b":c https://x"#, "curl -u [REDACTED:password] https://x"),
    ("curl -u admin:$'pass word' https://x", "curl -u [REDACTED:password] https://x"),
    ("curl -u admin:abc'def ghi' https://x", "curl -u [REDACTED:password] https://x"),
    (#"curl -u 'me':'pa ss'"wo rd" https://x"#, "curl -u [REDACTED:password] https://x"),
    ("curl -u admin:'pass word", "curl -u [REDACTED:password]"),
    (#"curl -u admin:"pass word"#, "curl -u [REDACTED:password]"),
    ("curl -u 'admin':'pass word", "curl -u [REDACTED:password]"),
    ("curl -u admin:$'password", "curl -u [REDACTED:password]"),
    ("curl https://x \\\n  -u admin:hunter2", "curl https://x \\\n  -u [REDACTED:password]"),
    ("mysqldump shop \\\r\n  -phunter2", "mysqldump shop \\\r\n  -p[REDACTED:password]"),
    ("mysql -u root -p\"correct horse\" shop", "mysql -u root -p[REDACTED:password] shop"),
])
func masksQuotedCommandPasswordsWithSpaces(input: String, expected: String) {
    #expect(redactor.redact(input) == expected)
}

@Test(arguments: [
    "mysql -h db -u root -p shop",
    "mysql -P 3306 -h db.local",
    "tar -pcf backup.tar notes/",
    "curl https://x\nsudo -u admin:hunter2 id",
    "curl https://x\rsudo -u admin:hunter2 id",
    "curl https://x\u{2028}sudo -u admin:hunter2 id",
    "curl https://x\u{0085}sudo -u admin:hunter2 id",
    "mysql shop\rtar -pcf backup.tar notes/",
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

@Test(arguments: [
    "docker run -e DB_PASSWORD=Sup3rS3cret! -e ADMIN_PASSWORD=An0therS3cret -e "
        + "REDIS_PASSWORD=Th1rdS3cretValue redis",
    "password=" + String(repeating: "a ", count: 30) + "password=Th1rdS3cretValue",
])
func masksAPasswordThatStartsInsideAnEarlierPassword(line: String) {
    #expect(!redactor.redact(line).contains("3cretValue"))
}

@Test(arguments: [63, 64, 65, 257, 4097])
func masksTheWholeUnquotedPassword(length: Int) {
    let value = String(repeating: "x", count: length - 1) + "Z"
    let result = redactor.redactCollectingSecrets("password=\(value), next")
    #expect(result.text == "password=[REDACTED:password], next")
    #expect(result.secrets.map(\.text) == [value])
    #expect(redactor.redact(value, carrying: result.secrets) == "[REDACTED:password]")
}

@Test(arguments: [", next", "; next", "\r\nnext", "\nnext", ",", ";"])
func keepsSeparatorsAfterLongPasswords(separator: String) {
    let value = String(repeating: "東京,α;β ", count: 12) + "end"
    let input = "DB_PASS：\(value)\(separator)"
    #expect(redactor.redact(input) == "DB_PASS：[REDACTED:password]\(separator)")
}

@Test func masksLongPasswordsWithManyInternalSeparators() {
    let value = String(repeating: "x,", count: 65_536) + "end"
    let rule = Redactor(rules: [.passwordAssignment])
    #expect(rule.redact("pwd=\(value); next") == "pwd=[REDACTED:password]; next")
}

@Test(arguments: ["\"", "'"], [255, 256, 257, 4097])
func masksTheWholeQuotedAssignment(quote: String, length: Int) {
    let value = quote + String(repeating: "x", count: length - 1) + "Z" + quote
    let result = redactor.redactCollectingSecrets("password=\(value), next")
    #expect(result.text == "password=[REDACTED:password], next")
    #expect(result.secrets.map(\.text) == [value])
}

@Test(arguments: ["\"", "'"], [1, 2, 3, 4])
func onlyAnEvenNumberOfBackslashesLetsTheQuoteClose(quote: String, count: Int) {
    let prefix = quote + longPassword + String(repeating: "\\", count: count) + quote
    let value = count.isMultiple(of: 2) ? prefix : prefix + ", still; secret" + quote
    let result = redactor.redactCollectingSecrets("pwd=\(value); next")
    #expect(result.text == "pwd=[REDACTED:password]; next")
    #expect(result.secrets.map(\.text) == [value])
}

@Test(arguments: ["\"", "'"], ["", "\nnext", "\r\nnext"])
func anUnclosedQuotedAssignmentEndsAtTheLineBoundary(quote: String, boundary: String) {
    let value = quote + String(repeating: "x, y; \\" + quote, count: 65_536) + "end\\"
    let rule = Redactor(rules: [.passwordAssignment])
    #expect(rule.redact("pwd=\(value)\(boundary)") == "pwd=[REDACTED:password]\(boundary)")
}

@Test(arguments: ["\"", "'"], [64, 1024, 4096])
func masksANestedQuotedPasswordAcrossAnInternalSeparator(quote: String, length: Int) {
    let inner = quote + String(repeating: "x", count: length) + "\\" + quote + ", inner" + quote
    let value = "outer pwd=" + inner
    let result = redactor.redactCollectingSecrets("password=\(value); next")
    #expect(result.text == "password=[REDACTED:password]; next")
    #expect(result.secrets.map(\.text) == [value])
}

@Test func aNestedClosingQuoteBeforeTheSeparatorKeepsTheWholeOuterValueMasked() {
    let value = "outer pwd=\"" + String(repeating: "x", count: 4096) + "\" private tail"
    #expect(redactor.redact("password=\(value), next") == "password=[REDACTED:password], next")
}
