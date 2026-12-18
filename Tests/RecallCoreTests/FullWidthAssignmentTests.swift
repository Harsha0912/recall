import Foundation
import Testing

@testable import RecallCore

private let redactor = Redactor()

@Test(arguments: [
    ("password is：example", "password is：[REDACTED:password]"),
    ("password：hunter2", "password：[REDACTED:password]"),
    ("DB_PASS＝hunter2", "DB_PASS＝[REDACTED:password]"),
    ("password：\u{3000}hunter2", "password：\u{3000}[REDACTED:password]"),
    ("password：'tr0ub4dor 3'", "password：[REDACTED:password]"),
    ("PIN：4821", "PIN：[REDACTED:pin]"),
    ("my PIN is：4821", "my PIN is：[REDACTED:pin]"),
    ("security code＝382", "security code＝[REDACTED:pin]"),
    ("card number：4821 7733 0912", "card number：[REDACTED:card]"),
    ("api_key：" + FakeSecrets.randomValue, "api_key：[REDACTED:api-key]"),
    ("token＝ '" + FakeSecrets.randomValue + "'", "token＝ '[REDACTED:api-key]'"),
])
func masksValuesAfterFullWidthSigns(input: String, expected: String) {
    #expect(redactor.redact(input) == expected)
}

@Test func masksMultiByteValuesAfterAFullWidthColon() {
    let result = redactor.redactCollectingSecrets("🔒 東京 password：café東京１")

    #expect(result.text == "🔒 東京 password：[REDACTED:password]")
    #expect(result.secrets == [Redactor.Secret(text: "café東京１", mask: "[REDACTED:password]")])
}

@Test(arguments: [
    "時刻：12:30 比率＝3：4 注意：入力",
    "Note： see docs, keyboard＝US",
    "（password）",
    "password：",
    "password： [REDACTED:password]",
])
func leavesTextWithoutAFullWidthSecretAlone(input: String) {
    #expect(redactor.redact(input) == input)
}

@Test func keepsOtherMasksWhenAFullWidthValueIsMasked() {
    let text = "token: [REDACTED:api-key] 🔑 password：hunter2"

    #expect(redactor.redact(text) == "token: [REDACTED:api-key] 🔑 password：[REDACTED:password]")
}

@Test func carriesAFullWidthSecretIntoLaterText() {
    let found = redactor.secrets(in: "password：hunter2")

    #expect(found == [Redactor.Secret(text: "hunter2", mask: "[REDACTED:password]")])
    #expect(
        redactor.redact("東京 echo hunter2 done 🔑", carrying: found)
            == "東京 echo [REDACTED:password] done 🔑"
    )
}

@Test(arguments: [
    ("a=b", true),
    ("a:b", true),
    ("東京：", true),
    ("＝", true),
    ("（東京）、。", false),
    ("plain text 🔑", false),
    ("", false),
])
func findsAssignmentSigns(text: String, expected: Bool) {
    #expect(Redactor.containsAssignmentSign(text) == expected)
}
