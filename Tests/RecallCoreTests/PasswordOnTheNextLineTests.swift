import Testing

@testable import RecallCore

private let redactor = Redactor()
private let mixed = "xQ7vTb2K" + "mZ9rPd4w"
private let lettersOnly = "bcDFghJK" + "mnPQrtVX"
private let grouped = "qwzrtp-" + "xvbnm4-" + "Kjhgfd"
private let mask = "[REDACTED:password]"

@Test(arguments: [
    ("password:\n" + mixed, "password:\n" + mask),
    ("Account\npassword:\n" + lettersOnly + "\nRegion", "Account\npassword:\n" + mask + "\nRegion"),
    ("Password:\r\n" + grouped + "\r\nRegion", "Password:\r\n" + mask + "\r\nRegion"),
    ("password：\n" + mixed, "password：\n" + mask),
    ("DB_PASS ＝\r\n" + mixed, "DB_PASS ＝\r\n" + mask),
    (
        "🔒 pass\u{200B}word:\u{200B}\n\t" + mixed + " \nSave",
        "🔒 pass\u{200B}word:\u{200B}\n\t" + mask + " \nSave"
    ),
])
func masksAStrongValueOnTheLineBelowAPasswordLabel(input: String, expected: String) {
    #expect(redactor.redact(input) == expected)
}

@Test func reportsOnlyTheValueBelowTheLabelAsTheSecret() {
    let secrets = redactor.secrets(in: "Account\npassword: \r\n  " + mixed + "\nRegion")

    #expect(secrets == [Redactor.Secret(text: mixed, mask: mask)])
}

@Test(arguments: [
    "Password:\nRequirements",
    "Password:\nAuthentication",
    "Password:\n••••••••••••••••",
    "Password:\nEnter-your-password",
    "Password:\nsettings_and_privacy",
    "Password:\nshort1A",
    "Password:\n" + mixed + " is the example",
    "Password:\nSee " + mixed,
    "Password:\n\n" + mixed,
    "Password:\r\n\r\n" + mixed,
    "Password:\nRegion=" + mixed,
    "Password\n" + mixed,
    "Heading:\n" + mixed,
    "Passwords:\n" + mixed,
    "Password:\n[REDACTED:password]",
])
func leavesOrdinaryTextBelowAPasswordLabelAlone(text: String) {
    #expect(redactor.redact(text) == text)
}

@Test(arguments: [
    ("password: hunter2\n" + mixed, "password: " + mask + "\n" + mixed),
    ("password: \"hunter2\n" + mixed, "password: " + mask + "\n" + mixed),
    ("password:\npwd=hunter2", "password:\npwd=" + mask),
    ("password:\n" + mixed + "\n" + lettersOnly, "password:\n" + mask + "\n" + lettersOnly),
])
func keepsTheMasksOfValuesOnTheLabelLine(input: String, expected: String) {
    #expect(redactor.redact(input) == expected)
}

@Test(arguments: [
    (mixed, true),
    (lettersOnly, true),
    (grouped, true),
    ("Requirements", false),
    ("Forgot-Password?", false),
    ("settings_and_privacy", false),
    ("••••••••••••••••", false),
    ("hunter2hunter2", false),
    ("xQ7vTb2KmZ9", false),
])
func strongPasswordsMixKindsOfCharacters(candidate: String, expected: Bool) {
    #expect(SecretChecks.looksLikeStrongPassword(candidate) == expected)
}
