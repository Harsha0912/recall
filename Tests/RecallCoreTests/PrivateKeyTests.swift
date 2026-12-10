import Testing

@testable import RecallCore

private let redactor = Redactor()

private enum FakeKeys {
    static let pgpBegin = "-----BEGIN " + "PGP PRIVATE KEY BLOCK-----"
    static let pgpEnd = "-----END " + "PGP PRIVATE KEY BLOCK-----"
    static let body = "lQOYBGVhbXBsZQEIAL8xGk2rNw5d3c0v8Q1bP9mZQ2sT5vW7yZ9bC1dE3fG5hJ7k"
    static let lastLine = "AbCd9=="
}

@Test func masksPGPPrivateKeyBlocks() {
    let block = [
        FakeKeys.pgpBegin, "Version: Fake 1.0", "", FakeKeys.body, FakeKeys.body,
        "=Ab3d", FakeKeys.pgpEnd,
    ].joined(separator: "\n")
    #expect(redactor.redact("before\n\(block)\nafter") == "before\n[REDACTED:private-key]\nafter")
}

@Test func masksPuTTYPrivateLines() {
    let file = [
        "PuTTY-User-Key-File-3: ssh-ed25519",
        "Encryption: none",
        "Comment: test key",
        "Public-Lines: 1",
        FakeKeys.body,
        "Private-Lines: 2",
        FakeKeys.body,
        FakeKeys.lastLine,
        "Private-MAC: 0f1e2d3c4b5a69788796a5b4c3d2e1f00f1e2d3c4b5a69788796a5b4c3d2e1f0",
        "after",
    ].joined(separator: "\n")

    let result = redactor.redact(file)

    #expect(result.contains("Public-Lines: 1"))
    #expect(result.contains("[REDACTED:private-key]"))
    #expect(!result.contains("Private-Lines"))
    #expect(!result.contains(FakeKeys.lastLine))
    #expect(!result.contains("Private-MAC"))
    #expect(result.hasSuffix("\nafter"))
}

@Test func masksPEMBodyWhenOnlyTheEndLineIsVisible() {
    let text = [
        "notes from the terminal", FakeKeys.body, FakeKeys.body, FakeKeys.lastLine,
        FakeSecrets.pemEnd, "after",
    ].joined(separator: "\n")
    #expect(
        redactor.redact(text) == "notes from the terminal\n[REDACTED:private-key]\nafter"
    )
}

@Test func endLineMaskingStopsAtTheFirstLineThatIsNotBase64() {
    let text = ["keep this line", "", FakeKeys.body, FakeSecrets.pemEnd].joined(separator: "\n")
    #expect(redactor.redact(text) == "keep this line\n\n[REDACTED:private-key]")
}

@Test func masksAnIndentedPEMBodyWhenOnlyTheEndLineIsVisible() {
    let text = [
        "tls:", "  key: |", "    \(FakeKeys.body)", "    \(FakeKeys.body)",
        "    \(FakeKeys.lastLine)", "    \(FakeSecrets.pemEnd)", "  cert: none",
    ].joined(separator: "\n")
    #expect(redactor.redact(text) == "tls:\n  key: |\n[REDACTED:private-key]\n  cert: none")
}

@Test func masksATabIndentedPEMBodyWhenOnlyTheEndLineIsVisible() {
    let text = ["\t\(FakeKeys.body)", "\t\(FakeKeys.lastLine)", "\t\(FakeSecrets.pemEnd)"]
        .joined(separator: "\n")
    #expect(redactor.redact(text) == "[REDACTED:private-key]")
}

@Test func masksAQuotedPEMBodyWhenOnlyTheEndLineIsVisible() {
    let text = [
        "> Here is the key:", "> \(FakeKeys.body)", "> > \(FakeKeys.body)",
        "> \(FakeKeys.lastLine)", "> \(FakeSecrets.pemEnd)", "Thanks",
    ].joined(separator: "\n")
    #expect(redactor.redact(text) == "> Here is the key:\n[REDACTED:private-key]\nThanks")
}

@Test func masksAPEMBodyInAListItemWhenOnlyTheEndLineIsVisible() {
    let text = [
        "Keys:", "- \(FakeKeys.body)", "  \(FakeKeys.lastLine)", "  \(FakeSecrets.pemEnd)",
    ].joined(separator: "\n")
    #expect(redactor.redact(text) == "Keys:\n[REDACTED:private-key]")
}

@Test(arguments: ["* ", "+ ", "1. ", "12. "])
func masksAPEMBodyInAMarkedListWhenOnlyTheEndLineIsVisible(marker: String) {
    let text = [
        "Keys:", "\(marker)\(FakeKeys.body)", "\(marker)\(FakeKeys.lastLine)",
        "\(marker)\(FakeSecrets.pemEnd)",
    ].joined(separator: "\n")
    #expect(redactor.redact(text) == "Keys:\n[REDACTED:private-key]")
}

@Test func masksAPEMBodyWhoseLinesEndInSpaces() {
    let text = ["notes:", "\(FakeKeys.body)  ", "\(FakeKeys.lastLine)\t", FakeSecrets.pemEnd]
        .joined(separator: "\n")
    #expect(redactor.redact(text) == "notes:\n[REDACTED:private-key]")
}

@Test(arguments: [
    (["Folders:", "- Inbox", "- Sent", "- Archive"], "> "),
    (["Folders:", "- Inbox", "- Sent", "- Archive"], "- "),
    (["Folders:", "* Inbox", "* Sent", "* Archive"], "* "),
    (["Folders:", "+ Inbox", "+ Sent", "+ Archive"], "+ "),
    (["Steps:", "1. Open", "2. Copy", "3. Paste"], "12. "),
    (["Folders:", "- keep", "- this"], ""),
    (["Bob wrote:", "> Here you go", "> cheers"], "> "),
])
func keepsListAndQuoteLinesAboveAKeyTail(above: [String], marker: String) {
    let key = [
        "\(marker)\(FakeKeys.body)", "\(marker)\(FakeKeys.lastLine)",
        "\(marker)\(FakeSecrets.pemEnd)",
    ]
    let text = (above + key).joined(separator: "\n")
    #expect(redactor.redact(text) == (above + ["[REDACTED:private-key]"]).joined(separator: "\n"))
}

@Test func masksAQuotedPGPBodyWithItsChecksumWhenOnlyTheEndLineIsVisible() {
    let text = [
        "> cheers", "> \(FakeKeys.body)", "> \(FakeKeys.lastLine)", "> =Ab3d",
        "> \(FakeKeys.pgpEnd)",
    ].joined(separator: "\n")
    #expect(redactor.redact(text) == "> cheers\n[REDACTED:private-key]")
}

@Test func masksIndentedPuTTYPrivateLines() {
    let file = [
        "ppk: |",
        "  Public-Lines: 1",
        "  \(FakeKeys.body)",
        "  Private-Lines: 2",
        "  \(FakeKeys.body)",
        "\t\(FakeKeys.lastLine)",
        "  Private-MAC: 0f1e2d3c4b5a69788796a5b4c3d2e1f00f1e2d3c4b5a69788796a5b4c3d2e1f0",
        "after",
    ].joined(separator: "\n")

    let result = redactor.redact(file)

    #expect(result.contains("Public-Lines: 1"))
    #expect(result.contains("[REDACTED:private-key]"))
    #expect(!result.contains("Private-Lines"))
    #expect(!result.contains(FakeKeys.lastLine))
    #expect(!result.contains("Private-MAC"))
    #expect(result.hasSuffix("\nafter"))
}
