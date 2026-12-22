import Foundation
import RecallStorage
import Testing

@testable import RecallApp

@Test func meetingNotesAcceptsOnlyCompletedFiniteRanges() {
    let now = Date(timeIntervalSince1970: 100)
    #expect(MeetingNotesRange(start: now, end: now, now: now) == nil)
    #expect(MeetingNotesRange(start: now, end: now.addingTimeInterval(1), now: now) == nil)
    #expect(MeetingNotesRange(start: .distantPast, end: now, now: now) != nil)
    #expect(
        MeetingNotesRange(
            start: Date(timeIntervalSince1970: .nan),
            end: now,
            now: now
        ) == nil
    )
}

@Test func meetingNotesContextPreservesExactRangeAcrossMidnight() throws {
    let start = Date(timeIntervalSince1970: 86_399.125)
    let end = start.addingTimeInterval(2)
    let range = try #require(MeetingNotesRange(start: start, end: end, now: end))
    let context = range.context(participants: "  Guest A, reviewer  ")
    #expect(context.contains("1970-01-01T23:59:59.125Z"))
    #expect(context.contains("1970-01-02T00:00:01.125Z"))
    #expect(
        context.contains("User-supplied participant names or tags, unverified: Guest A, reviewer")
    )
    #expect(context.contains("Do not invent attendees"))
    #expect(!range.context(participants: " \n ").contains("User-supplied"))
}

@Test func meetingNotesWithholdsBoundaryAndHiddenSpeech() throws {
    let start = Date(timeIntervalSince1970: 100)
    let end = start.addingTimeInterval(60)
    let range = try #require(MeetingNotesRange(start: start, end: end, now: end))
    #expect(range.permits(startedAt: start, endedAt: end, hidden: []))
    #expect(!range.permits(startedAt: start.addingTimeInterval(-1), endedAt: end, hidden: []))
    #expect(!range.permits(startedAt: start, endedAt: end.addingTimeInterval(1), hidden: []))
    #expect(!range.permits(startedAt: end, endedAt: end, hidden: []))
    #expect(!range.permits(startedAt: end, endedAt: start, hidden: []))
    #expect(
        !range.permits(
            startedAt: start,
            endedAt: end,
            hidden: [DateInterval(start: start.addingTimeInterval(5), duration: 1)]
        )
    )
    #expect(
        range.permits(
            startedAt: start,
            endedAt: end,
            hidden: [DateInterval(start: end.addingTimeInterval(1), duration: 1)]
        )
    )
}

@Test func meetingDraftSeparatesContextFromEditedNotes() throws {
    let range = try #require(
        MeetingNotesRange(
            start: Date(timeIntervalSince1970: 5),
            end: Date(timeIntervalSince1970: 15)
        )
    )
    var draft = MeetingNotesDraft()
    let invite = MeetingInvite(title: "Original", invited: ["Guest"])
    #expect(!draft.context(range: range, app: .zoom).contains("Guest"))
    draft.accept(invite)
    #expect(draft.title == "Original")
    #expect(draft.participants == "Guest")
    draft.title = "Edited title"
    draft.notes = "Private draft"
    draft.participants = "Edited guest"
    draft.accept(invite)
    let context = draft.context(range: range, app: .zoom)
    #expect(context.contains("unverified Calendar invitation"))
    #expect(context.contains("Edited guest"))
    #expect(context.contains("only microphone transcript"))
    #expect(!context.contains("Private draft"))
    #expect(!context.contains("Edited title"))
    #expect(draft.export.contains("Private draft"))
    #expect(draft.export.contains("Edited title"))
    #expect(draft.export.contains("Edited guest"))
    #expect(!draft.export.contains("$recall-context"))
}

@Test func meetingDraftPreservesTypedLabelsOnTitleSuggestion() throws {
    let range = try #require(
        MeetingNotesRange(
            start: Date(timeIntervalSince1970: 5),
            end: Date(timeIntervalSince1970: 15)
        )
    )
    var draft = MeetingNotesDraft()
    draft.participants = "My label"
    draft.accept(MeetingInvite(title: "Title", invited: ["Guest"]))
    let context = draft.context(range: range, app: .teams)
    #expect(context.contains("My label"))
    #expect(!context.contains("Calendar"))
    #expect(!draft.export.contains("Guest"))
}

@Test func meetingPreviewBoundsAndFiltersSources() throws {
    let range = try #require(
        MeetingNotesRange(
            start: Date(timeIntervalSince1970: 5),
            end: Date(timeIntervalSince1970: 15)
        )
    )
    let mic = TranscriptRecord(
        stream: .mic,
        startedAt: range.start,
        endedAt: range.end,
        text: "Local"
    )
    let system = TranscriptRecord(
        stream: .system,
        startedAt: range.start,
        endedAt: range.end,
        text: "Remote"
    )
    let zoom = try MeetingNotesPreview.preview([system, mic], range: range, app: .zoom, hidden: [])
    #expect(zoom.lines.map(\.quote) == ["Local"])
    let empty = try MeetingNotesPreview.preview([system], range: range, app: .zoom, hidden: [])
    #expect(empty.lines.isEmpty)
    #expect(!empty.partial)
    let page = try MeetingNotesPreview.preview(
        Array(repeating: system, count: 501),
        range: range,
        app: .webex,
        hidden: []
    )
    #expect(page.partial)
    #expect(page.lines.count == 500)
}

@Test func meetingNotesExcludeTheLastInstantOfAMergedHiddenObservation() throws {
    let start = Date(timeIntervalSince1970: 240)
    let end = start.addingTimeInterval(20)
    let range = try #require(MeetingNotesRange(start: start, end: end))
    let hidden = DateInterval(start: start, duration: 5)
    #expect(!range.permits(startedAt: hidden.end, endedAt: end, hidden: [hidden]))
    #expect(
        range.permits(
            startedAt: hidden.end.addingTimeInterval(0.01),
            endedAt: end,
            hidden: [hidden]
        )
    )
}

@Test func meetingInviteSuggestionsRespectFieldsClearedDuringLookup() {
    let invite = MeetingInvite(title: "First meeting", invited: ["Guest"])
    var draft = MeetingNotesDraft()
    let before = draft.edits
    draft.title = "Editing"
    draft.title = ""
    draft.accept(invite, requestedAt: before)
    #expect(draft.title == "")
    #expect(draft.participants == "Guest")
    let next = draft.edits
    draft.participants = ""
    draft.accept(invite, requestedAt: next)
    #expect(draft.participants == "")
    #expect(draft.title == "First meeting")
}

@Test func timesAreLocalInTheWindowAndExactInCopiedText() throws {
    let start = Date(timeIntervalSince1970: 1_797_886_836.672)
    let range = try #require(
        MeetingNotesRange(
            start: start,
            end: start.addingTimeInterval(120),
            now: start.addingTimeInterval(120)
        )
    )
    let locale = Locale(identifier: "en_US")
    let pacific = try #require(TimeZone(identifier: "America/Los_Angeles"))
    let tokyo = try #require(TimeZone(identifier: "Asia/Tokyo"))
    func plain(_ text: String) -> String {
        text.map { $0.isWhitespace ? " " : String($0) }.joined()
    }
    let shown = plain(range.shown(locale: locale, timeZone: pacific))
    #expect(shown.contains("Dec 21, 2026"))
    #expect(shown.contains("1:00"))
    #expect(shown.contains("1:02 PM"))
    #expect(plain(range.shown(locale: locale, timeZone: tokyo)).contains("Dec 22, 2026"))
    let clock = plain(MeetingNotesRange.clock(start, locale: locale, timeZone: pacific))
    #expect(clock == "1:00:36 PM")
    let copied = MeetingNotesDraft().context(range: range, app: .webex)
    #expect(copied.contains("2026-12-21T21:00:36.672Z to 2026-12-21T21:02:36.672Z"))
}
