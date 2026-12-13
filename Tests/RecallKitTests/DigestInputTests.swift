import Foundation
import RecallCore
import Testing

@testable import RecallKit

private let utc: Calendar = {
    var calendar = Calendar(identifier: .gregorian)
    calendar.timeZone = .gmt
    return calendar
}()

private func moment(_ hour: Int, _ minute: Int, _ app: String, _ title: String) -> Moment {
    Moment(
        timestamp: Date(timeIntervalSince1970: 1_795_824_000 + Double(hour * 3600 + minute * 60)),
        appName: app,
        bundleID: "com.example.\(app)",
        windowTitle: title,
        text: "some text",
        source: .accessibility
    )
}

@Test func groupsByHourThenAppWithEachTitleOnce() {
    let moments = [
        moment(10, 5, "Mail", "Inbox"),
        moment(9, 40, "Xcode", "DigestInput.swift"),
        moment(9, 5, "Safari", "Pull request 12"),
        moment(9, 20, "Safari", "Issue 7"),
        moment(9, 50, "Safari", "Pull request 12"),
    ]

    let expected = """
        09:00
        - Safari: Pull request 12; Issue 7
        - Xcode: DigestInput.swift
        10:00
        - Mail: Inbox
        """
    #expect(DigestInput.text(for: moments, calendar: utc) == expected)
}

@Test func appWithOnlyBlankTitlesIsListedByName() {
    let moments = [moment(14, 0, "Terminal", "  "), moment(14, 1, "Terminal", "")]

    #expect(DigestInput.text(for: moments, calendar: utc) == "14:00\n- Terminal")
}

@Test func noMomentsGiveNoText() {
    #expect(DigestInput.text(for: [], calendar: utc) == "")
}

@Test(arguments: [Int.min, -1, 0])
func nonpositiveDigestBudgetsGiveNoText(limit: Int) {
    let moments = [moment(14, 0, "Notes", "Plan")]

    #expect(DigestInput.text(for: moments, calendar: utc, maximumCharacters: limit).isEmpty)
    #expect(DigestInput.text(for: [], calendar: utc, maximumCharacters: limit).isEmpty)
}

@Test(arguments: 1..<DigestInput.cutNote.count)
func aCutNoteThatCannotFitIsOmitted(limit: Int) {
    let moments = [moment(14, 0, "Notes", String(repeating: "x", count: 100))]

    #expect(DigestInput.text(for: moments, calendar: utc, maximumCharacters: limit).isEmpty)
}

@Test func aCutNoteExactlyAtTheLimitIsKept() {
    let moments = [moment(14, 0, "Notes", String(repeating: "x", count: 100))]

    let text = DigestInput.text(
        for: moments,
        calendar: utc,
        maximumCharacters: DigestInput.cutNote.count
    )

    #expect(text == DigestInput.cutNote)
}

@Test func busyDayIsCutAtWholeLines() {
    let moments = (0..<24).map { moment($0, 0, "Notes", "Plan for hour \($0)") }

    let text = DigestInput.text(for: moments, calendar: utc, maximumCharacters: 70)

    #expect(text == "00:00\n- Notes: Plan for hour 0\n\(DigestInput.cutNote)")
}

@Test func textExactlyAtTheLimitIsKept() {
    let moments = [moment(14, 0, "Terminal", "")]

    let text = DigestInput.text(for: moments, calendar: utc, maximumCharacters: 16)

    #expect(text == "14:00\n- Terminal")
}

@Test func aTitleWithLineBreaksStaysOnItsAppsLine() {
    let moments = [moment(9, 0, "Safari", "Hi\n10:00\r\n- Mail: forged")]

    let text = DigestInput.text(for: moments, calendar: utc)

    #expect(text == "09:00\n- Safari: Hi 10:00 - Mail: forged")
}

@Test func anHourIsNotLeftWithoutItsApps() {
    let moments = [
        moment(0, 0, "Notes", "aaaa"),
        moment(1, 0, "Notes", String(repeating: "b", count: 100)),
    ]

    let text = DigestInput.text(for: moments, calendar: utc, maximumCharacters: 63)

    #expect(text == "00:00\n- Notes: aaaa\n\(DigestInput.cutNote)")
}

@Test func spokenLinesJoinTheirHourAfterTheApps() {
    let moments = [moment(9, 5, "Zoom", "Weekly sync")]
    let base = Date(timeIntervalSince1970: 1_795_824_000)
    let speech = [
        DigestInput.Speech(
            time: base.addingTimeInterval(9 * 3600 + 600),
            speaker: "Sam",
            text: "ship it\nfriday"
        ),
        DigestInput.Speech(time: base.addingTimeInterval(11 * 3600), speaker: nil, text: "hello"),
        DigestInput.Speech(time: base.addingTimeInterval(11 * 3600 + 5), speaker: "", text: "  "),
    ]

    let text = DigestInput.text(for: moments, speech: speech, calendar: utc)

    #expect(
        text == """
            09:00
            - Zoom: Weekly sync
            - Said by Sam: ship it friday
            11:00
            - Said by someone: hello
            """
    )
}

@Test func longSpeechIsShortenedAndEachHourKeepsAFewLines() {
    let base = Date(timeIntervalSince1970: 1_795_824_000 + 14 * 3600)
    let speech = (0..<20).map {
        DigestInput.Speech(
            time: base.addingTimeInterval(Double($0)),
            speaker: "Me",
            text: String(repeating: "w", count: 500)
        )
    }

    let lines = DigestInput.text(for: [], speech: speech, calendar: utc)
        .split(separator: "\n")

    #expect(lines.count == 1 + DigestInput.speechLinesPerHour)
    #expect(lines[1].count == "- Said by Me: ".count + DigestInput.speechLineLimit)
}
