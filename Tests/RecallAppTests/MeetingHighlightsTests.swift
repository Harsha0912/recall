import Foundation
import Testing

@testable import RecallApp

private func clock(_ second: Double) -> String {
    MeetingNotesRange.clock(Date(timeIntervalSince1970: second))
}

private func excerptLine(_ quote: String, _ second: Int = 0, stream: String = "Microphone")
    -> MeetingNotesLine
{
    MeetingNotesLine(
        id: second,
        recordID: nil,
        time: Date(timeIntervalSince1970: Double(second)),
        stream: stream,
        quote: quote
    )
}

@Test func highlightsPreserveMaskedEvidenceAndNegation() {
    let lines = [
        excerptLine("Good morning."),
        excerptLine("We decided not to ship.", 1),
        excerptLine("I’ll ask [REDACTED] first.", 2, stream: "System audio"),
        excerptLine("We agreed to wait?", 3),
    ]
    let draft = MeetingHighlights.draft(lines: lines, partial: false)
    #expect(
        draft == """
            Unverified excerpts for review. English cues may miss other languages.
            - Possible decision [\(clock(1)) · Microphone] “We decided not to ship.”
            - Possible action [\(clock(2)) · System audio] “I’ll ask [REDACTED] first.”
            - Possible question [\(clock(3)) · Microphone] “We agreed to wait?”
            """
    )
}

@Test func sparseHighlightsKeepOriginalLanguageAndFirstSource() {
    let lines = [
        excerptLine("Über  zwei Wochen."),
        excerptLine("ÜBER zwei WOCHEN.", 1, stream: "System audio"),
        excerptLine("まだ送らないでください。", 2),
        excerptLine("متى نبدأ؟", 3),
    ]
    let draft = MeetingHighlights.draft(lines: lines, partial: true)
    #expect(draft.contains("Only part of the transcript"))
    #expect(draft.contains("“Über  zwei Wochen.”"))
    #expect(!draft.contains("System audio"))
    #expect(draft.contains("“まだ送らないでください。”"))
    #expect(draft.contains("Possible question [\(clock(3)) · Microphone] “متى نبدأ؟”"))
}

@Test func quotesCarryAShortLocalTimeAndAnEmptyDraftStaysEmpty() {
    let time = Date(timeIntervalSince1970: 1_700_000_001.2)
    let text = MeetingNotesRange.clock(time)
    #expect(text.count <= 16 && !text.contains("2023") && !text.contains(".200"))
    #expect(text == time.formatted(.dateTime.hour().minute().second()))
    var draft = MeetingNotesDraft()
    draft.occasion = "Webex, today"
    #expect(draft.export.isEmpty)
    draft.notes = "Order the ninety"
    #expect(draft.export.contains("Webex, today") && draft.export.hasSuffix("Order the ninety"))
}

@Test func highlightsSkipUnusableLinesWithoutClipping() {
    let long = "We agreed " + String(repeating: "a", count: 230) + " only if approved."
    let lines = [
        excerptLine(" \n "), excerptLine("..."), excerptLine(long), excerptLine("Yes\nNo"),
    ]
    #expect(MeetingHighlights.draft(lines: [], partial: false).isEmpty)
    #expect(MeetingHighlights.draft(lines: lines, partial: true).isEmpty)
}

@Test func highlightsReserveRoomForLaterCues() {
    let context = (0..<10).map { excerptLine("Topic \($0)") }
    let actions = (0..<10).map { excerptLine("We will check \($0)") }
    let decisions = (0..<10).map { excerptLine("We agreed on \($0)") }
    let questions = (0..<10).map { excerptLine("When is \($0)?") }
    let lines = context + actions + decisions + questions
    let draft = MeetingHighlights.draft(lines: lines, partial: false)
    #expect(draft == MeetingHighlights.draft(lines: lines, partial: false))
    #expect(draft.split(separator: "\n").count == 7)
    #expect(draft.contains("When is 1?"))
    #expect(!draft.contains("Topic"))
    #expect(
        MeetingHighlights.draft(lines: context, partial: false).split(separator: "\n").count == 4
    )
}
