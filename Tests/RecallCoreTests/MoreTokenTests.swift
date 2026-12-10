import Testing

@testable import RecallCore

private let redactor = Redactor()

/// Prefixes glued at run time so secret scanners do not flag this file.
@Test(arguments: [
    "xa" + "pp-1-A0123BCDEFG-1234567890123-" + FakeSecrets.body36,
    "xo" + "xe-1-" + FakeSecrets.body36,
    "gl" + "pat-" + "Ab3dE5gH7jK9mN1pQ3sT",
    "gl" + "pat-" + FakeSecrets.body36 + ".01.0x1ab2c3d4e",
    "wh" + "sec_" + "MfKQ9r8GKYqrTwjUPD8ILPZIo2LaLaSw+9/Ab3dE5g=",
    "GO" + "CSPX-" + "Ab3dE5gH7jK9mN1pQ3sT5vW7yZ9b",
])
func masksMoreTokenFormats(token: String) {
    #expect(redactor.redact("before \(token) after") == "before [REDACTED:api-key] after")
}

/// Misreads that Vision OCR makes on tokens: `x0xb-` for `xoxb-`, `|` for a
/// capital I and a slashed O (U+00D8) for a zero.
@Test(arguments: [
    "x0" + "xb-" + "1234567890-0987654321-" + "AbCdEfGhIjKlMnOp",
    "x0" + "xb-" + "1234567890-\u{D8}987654321-" + "AbCdEfGh|jKlMnOp",
    "gh" + "p_" + "Ab3dE5gH7j|9mN1pQ3sT5vW7yZ9bC1dE3fG5",
    "gh" + "p_" + "Ab3dE5gH7j|9mN1pQ3sT5vW7yZ9bC1dE3f\u{D8}5",
    "github" + "_pat_" + "11ABCDEFG\u{D8}123456789|_" + FakeSecrets.body36,
])
func masksTokensWithOCRMisreads(token: String) {
    #expect(redactor.redact("before \(token) after") == "before [REDACTED:api-key] after")
}

@Test func masksBasicAuthorizationHeader() {
    let header = "-H 'Authorization: Basic " + "dXNlcjpodW50ZXIy" + "'"
    #expect(redactor.redact(header) == "-H 'Authorization: Basic [REDACTED:password]'")
}

@Test func keepsTheWordBasicInPlainText() {
    let text = "Basic dXNlcjpodW50ZXIy is the plan name"
    #expect(redactor.redact(text) == text)
}

/// Code often writes the header as a quoted key, as in a dict or JSON object.
@Test(arguments: [
    ("{'Authorization': 'Basic ", "'}"),
    ("\"Authorization\": \"Basic ", "\""),
    ("{headers: {Authorization: 'Basic ", "'}}"),
])
func masksBasicAuthorizationInCode(before: String, after: String) {
    let code = before + "dXNlcjpodW50ZXIy" + after
    #expect(redactor.redact(code) == before + "[REDACTED:password]" + after)
}
