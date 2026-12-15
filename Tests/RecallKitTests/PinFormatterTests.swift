import Foundation
import RecallStorage
import Testing

@testable import RecallKit

@Test func pinsPrintOneLinePerPinAndSkipMissingFields() {
    let utc = TimeZone(identifier: "UTC") ?? .current
    let pins = [
        Pin(
            time: Date(timeIntervalSince1970: 60),
            app: "Safari",
            title: "Docs",
            url: "https://example.com",
            note: "read later"
        ),
        Pin(time: Date(timeIntervalSince1970: 0), app: "Notes", title: "Plan\u{1B}[2J"),
    ]

    let lines = [
        "1970-01-01 00:01:00  Safari  Docs  https://example.com  read later",
        "1970-01-01 00:00:00  Notes  Plan[2J",
    ]

    #expect(PinFormatter.text(pins, timeZone: utc) == lines.joined(separator: "\n"))
    #expect(PinFormatter.text([], timeZone: utc) == "No pins yet.")
}
