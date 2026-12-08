import Foundation
import Testing

@testable import RecallCore

/// Text shaped to make a careless regex slow.
///
/// A pattern like `[a-z.-]*key` tries every start position and scans to the
/// end of the run from each one, so 50,000 characters can take a minute.
/// Each rule must bound its repeats, so all of these finish fast.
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
]

@Test(arguments: hostileUnits)
func redactsHostileTextFast(unit: String) {
    let text = String(repeating: unit, count: 50_000 / unit.count + 1)

    let start = ContinuousClock.now
    _ = Redactor().redact(text)
    let elapsed = ContinuousClock.now - start

    print("redacting 50,000 characters of \(unit.debugDescription) took \(elapsed)")
    // Generous so a slow CI runner does not fail. Each one takes a few
    // milliseconds on a laptop.
    #expect(elapsed < .seconds(2))
}
