import AppKit
import Testing

@testable import RecallApp

@MainActor
@Test func meetingMenuFitsWithAFrontWindowAndAnActiveTimeMarker() {
    let renderer = StatusMenuRenderer { _ in Issue.record("Drawing a menu took an action") }
    let target = MeetingEndpoint(app: .teams, pid: 7)
    let today = Date(timeIntervalSince1970: 1_700_000_000)
    let review = MeetingReview(
        id: UUID(),
        app: .webex,
        start: today.addingTimeInterval(-600),
        end: today
    )
    var state = MenuState()
    state.isDatabaseOpen = true
    state.lastTick = .recording
    state.frontApp = FrontApp(name: "Code", bundleID: "test.code")
    state.contextRange = .marking
    for phase in [
        MeetingStatus(offer: MeetingOffer(id: UUID(), endpoint: target)),
        MeetingStatus(waiting: target, episode: UUID()),
        MeetingStatus(active: target, episode: UUID()),
        MeetingStatus(
            active: MeetingEndpoint(app: .zoom, pid: 7),
            microphoneOnly: true,
            soundStopped: true,
            episode: UUID()
        ),
        MeetingStatus(
            active: MeetingEndpoint(app: .meet, pid: 7),
            microphoneOnly: true,
            soundStopped: true,
            episode: UUID()
        ),
        MeetingStatus(notice: .audioStopped),
        MeetingStatus(notice: .notConfirmed),
        MeetingStatus(notice: .microphone),
    ] {
        state.meeting = phase
        state.meeting.previous = review
        let menu = NSMenu()
        renderer.populate(menu, state: state)
        #expect(menu.item(withTitle: "Review Last Meeting…")?.isEnabled == true)
        #expect(menu.item(withTitle: "Stop and Copy Time Range")?.isEnabled == true)
        if let notice = phase.notice {
            #expect(menu.item(withTitle: notice.menuTitle)?.isEnabled == true)
        }
        #expect(menu.size.width <= 320)
        #expect(menu.size.height < 768)
    }
}
