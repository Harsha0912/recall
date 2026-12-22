import Foundation
import os
import Testing

@testable import RecallApp

private func instant(_ seconds: Double) -> Date {
    Date(timeIntervalSince1970: seconds)
}

private func fixture(
    _ link: String = "https://us02web.zoom.us/j/123",
    start: Double = 100,
    end: Double = 200,
    title: String = "Design review"
) -> MeetingInviteEvent {
    MeetingInviteEvent(
        start: instant(start),
        end: instant(end),
        url: URL(string: link),
        title: title
    )
}

private func suggestion(_ events: [MeetingInviteEvent], app: MeetingApp = .zoom) -> MeetingInvite? {
    MeetingInviteEvent.match(events, app: app, start: instant(90), end: instant(110))
}

@Test func meetingInviteRequiresOneEligibleOverlap() {
    #expect(suggestion([fixture()])?.title == "Design review")
    #expect(suggestion([fixture(), fixture(title: "Other")]) == nil)
    #expect(suggestion([fixture(), fixture(title: "hidden@example.invalid")]) == nil)
    var canceled = fixture()
    canceled.canceled = true
    var allDay = fixture()
    allDay.allDay = true
    var declined = fixture()
    declined.attendees = [.init(name: "Self", currentUser: true, declined: true)]
    let excluded = [
        canceled, allDay, declined, fixture(start: 110), fixture(start: 10, end: 90),
        fixture(start: 100, end: 100), fixture(start: 105, end: 95),
    ]
    for event in excluded {
        #expect(suggestion([event]) == nil)
    }
    #expect(suggestion(excluded + [fixture()])?.title == "Design review")
}

@Test func meetingInviteRequiresExplicitProviderHost() {
    for (app, host) in [
        (MeetingApp.teams, "teams.microsoft.com"), (.teams, "teams.live.com"),
        (.zoom, "ZOOM.US"), (.webex, "sample.webex.com"), (.meet, "meet.google.com"),
    ] {
        let event = fixture("https://\(host)/join")
        for candidate in MeetingApp.allCases {
            let matched = suggestion([event], app: candidate) != nil
            #expect(matched == (app == candidate))
        }
    }
    for link in [
        "https://evilzoom.us", "https://zoom.us.example.invalid", "https://zoom.us@other.invalid",
        "https://other.invalid@zoom.us", "https://other.invalid/?next=https://zoom.us",
        "https://notwebex.com", "https://teams.microsoft.com.invalid", "http://zoom.us/j/1",
        "https://meet.google.com.invalid", "https://zoom.us:8000", "https://a..zoom.us",
        "zoom.us/j/123",
    ] {
        for app in MeetingApp.allCases {
            #expect(suggestion([fixture(link)], app: app) == nil)
        }
    }
    let missing = MeetingInviteEvent(
        start: instant(100),
        end: instant(200),
        url: nil,
        title: "https://zoom.us/j/1"
    )
    #expect(suggestion([missing, fixture()]) != nil)
    #expect(suggestion([missing]) == nil)
}

@Test func meetingInviteReturnsOnlyDistinctInvitedDisplayNames() {
    let unsafe = [
        "Guest <guest@example.invalid>", "guest@example.invalid", "https://zoom.us",
        "example.invalid", "Guest\nSpeaker", "Guest\u{202E}A", "Guest\u{0}B", "[tag]", "   ",
        String(repeating: "A", count: 257),
    ]
    for text in unsafe {
        var event = fixture(title: text)
        event.attendees = [
            .init(name: "Self", currentUser: true), .init(name: "Absent", declined: true),
            .init(name: "Room", person: false), .init(name: nil), .init(name: text),
            .init(name: "  Guest   A "), .init(name: "guest a"), .init(name: "Zoë O’Neil"),
        ]
        #expect(
            suggestion([event]) == MeetingInvite(title: nil, invited: ["Guest A", "Zoë O’Neil"])
        )
        #expect(suggestion([fixture(title: text)]) == nil)
    }
}

@Test func meetingInviteSkipsReadsWithoutAccessOrValidDates() async {
    let unexpected: @Sendable (Date, Date) -> [MeetingInviteEvent] = { _, _ in
        Issue.record("Unexpected event read")
        return []
    }
    let denied = MeetingInviteReader(hasAccess: { false }, events: unexpected)
    #expect(await denied.match(app: .zoom, start: instant(90), end: instant(110)) == nil)
    let allowed = MeetingInviteReader(hasAccess: { true }, events: unexpected)
    for start in [instant(.nan), instant(111), instant(110), instant(-86_400)] {
        #expect(await allowed.match(app: .zoom, start: start, end: instant(110)) == nil)
    }
    let synthetic = MeetingInviteReader(hasAccess: { true }) { start, end in
        #expect(start == instant(90))
        #expect(end == instant(110))
        return [fixture()]
    }
    let result = await synthetic.match(app: .zoom, start: instant(90), end: instant(110))
    #expect(result == MeetingInvite(title: "Design review", invited: []))
}

@Test func meetingInviteDropsCanceledRead() async {
    let reader = MeetingInviteReader(hasAccess: { true }) { _, _ in
        withUnsafeCurrentTask { $0?.cancel() }
        return [fixture()]
    }
    let lookup = Task { await reader.match(app: .zoom, start: instant(90), end: instant(110)) }
    #expect(await lookup.value == nil)
}

@Test func meetingInviteDropsResultsAfterRevocation() async {
    let access = OSAllocatedUnfairLock(initialState: true)
    let reader = MeetingInviteReader(hasAccess: { access.withLock { $0 } }) { _, _ in
        access.withLock { $0 = false }
        return [fixture()]
    }
    #expect(await reader.match(app: .zoom, start: instant(90), end: instant(110)) == nil)
    #expect(!reader.authorized)
}

@Test func meetingInviteMatchingNeverAsksForPermissionInTheBackground() async {
    let unavailable = MeetingInviteReader(
        hasAccess: { false },
        request: {
            Issue.record("Passive matching requested Calendar access"); return true
        },
        events: { _, _ in
            Issue.record("Read an unauthorized calendar"); return []
        }
    )
    let match = await unavailable.match(app: .teams, start: instant(90), end: instant(110))
    #expect(match == nil)
    let denied = MeetingInviteReader(
        hasAccess: { false },
        request: { true },
        events: { _, _ in
            Issue.record("Read after revocation"); return []
        }
    )
    #expect(await !denied.authorizeFromButton())
    let allowed = MeetingInviteReader(
        hasAccess: { true },
        request: {
            Issue.record("Asked again after authorization"); return false
        },
        events: { _, _ in [] }
    )
    #expect(await allowed.authorizeFromButton())
}
