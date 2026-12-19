import Foundation
import Testing

@testable import RecallCore

private let hostileUnits = [
    "word-",
    "a.",
    "Zm9vYmFy-",
    "1 ",
    "4242 ",
    "-----BEGIN ",
    "eyJ-",
    "key=",
    "a://",
    "a\n",
    "MIIEvQIBADANBgkqhkiG9w0BAQEFAASCBKcwggSjAgEAAoIBAQC7MIIEvQIBADANB\n",
    "Private-Lines: 1\n",
    "curl -u ",
    "mysql -p",
    "password ",
    "password:\"",
    "--password ",
    "<password>",
    "DB_PASS=",
    "?token=",
    "PIN is 1 ",
    "pin: one ",
    "pin_",
    "card number is 4 ",
    "security code: 1.",
    "password is 1 ",
    "1-",
    "password：",
    "key＝a",
    "PIN is：1 ",
    "pin：1 ",
    "：",
    "password:\n",
    "password:\n\u{200B}",
    "password:\nxQ7vTb2KmZ9rPd4w ",
    "password:\nxQ7",
]

@Test(arguments: hostileUnits)
func redactsHostileTextFast(unit: String) {
    let text = String(repeating: unit, count: 50_000 / unit.count + 1)

    let start = ContinuousClock.now
    _ = Redactor().redact(text)
    let elapsed = ContinuousClock.now - start

    print("redacting 50,000 characters of \(unit.debugDescription) took \(elapsed)")
    #expect(elapsed < .seconds(2))
}
