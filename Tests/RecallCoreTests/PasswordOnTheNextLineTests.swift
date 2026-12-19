import Testing

@testable import RecallCore

private let redactor = Redactor()
private let mixed = "xQ7vTb2K" + "mZ9rPd4w"
private let lettersOnly = "bcDFghJK" + "mnPQrtVX"
private let grouped = "qwzrtp-" + "xvbnm4-" + "Kjhgfd"
private let mask = "[REDACTED:password]"

private let valuesBelowTheLabel: [(input: String, expected: String)] = [
    ("password:\n\(mixed)", "password:\n\(mask)"),
    ("Account\npassword:\n\(lettersOnly)\nRegion", "Account\npassword:\n\(mask)\nRegion"),
    ("Password:\r\n\(grouped)\r\nRegion", "Password:\r\n\(mask)\r\nRegion"),
    ("password：\n\(mixed)", "password：\n\(mask)"),
    ("DB_PASS ＝\r\n\(mixed)", "DB_PASS ＝\r\n\(mask)"),
    (
        "🔒 pass\u{200B}word:\u{200B}\n\t\(mixed) \nSave",
        "🔒 pass\u{200B}word:\u{200B}\n\t\(mask) \nSave"
    ),
]

@Test(arguments: valuesBelowTheLabel)
func masksAStrongValueOnTheLineBelowAPasswordLabel(input: String, expected: String) {
    #expect(redactor.redact(input) == expected)
}

@Test func reportsOnlyTheValueBelowTheLabelAsTheSecret() {
    let secrets = redactor.secrets(in: "Account\npassword: \r\n  \(mixed)\nRegion")

    #expect(secrets == [Redactor.Secret(text: mixed, mask: mask)])
}

private let ordinaryTextBelowTheLabel: [String] = [
    "Password:\nRequirements",
    "Password:\nAuthentication",
    "Password:\n••••••••••••••••",
    "Password:\nEnter-your-password",
    "Password:\nsettings_and_privacy",
    "Password:\nshort1A",
    "Password:\n\(mixed) is the example",
    "Password:\nSee \(mixed)",
    "Password:\n\n\(mixed)",
    "Password:\r\n\r\n\(mixed)",
    "Password:\nRegion=\(mixed)",
    "Password\n\(mixed)",
    "Heading:\n\(mixed)",
    "Passwords:\n\(mixed)",
    "Password:\n[REDACTED:password]",
]

@Test(arguments: ordinaryTextBelowTheLabel)
func leavesOrdinaryTextBelowAPasswordLabelAlone(text: String) {
    #expect(redactor.redact(text) == text)
}

private let valuesOnTheLabelLine: [(input: String, expected: String)] = [
    ("password: hunter2\n\(mixed)", "password: \(mask)\n\(mixed)"),
    ("password: \"hunter2\n\(mixed)", "password: \(mask)\n\(mixed)"),
    ("password:\npwd=hunter2", "password:\npwd=\(mask)"),
    ("password:\n\(mixed)\n\(lettersOnly)", "password:\n\(mask)\n\(lettersOnly)"),
]

@Test(arguments: valuesOnTheLabelLine)
func keepsTheMasksOfValuesOnTheLabelLine(input: String, expected: String) {
    #expect(redactor.redact(input) == expected)
}

private let strengthExamples: [(candidate: String, expected: Bool)] = [
    (mixed, true),
    (lettersOnly, true),
    (grouped, true),
    ("Requirements", false),
    ("Forgot-Password?", false),
    ("settings_and_privacy", false),
    ("••••••••••••••••", false),
    ("hunter2hunter2", false),
    ("xQ7vTb2KmZ9", false),
]

@Test(arguments: strengthExamples)
func strongPasswordsMixKindsOfCharacters(candidate: String, expected: Bool) {
    #expect(SecretChecks.looksLikeStrongPassword(candidate) == expected)
}
