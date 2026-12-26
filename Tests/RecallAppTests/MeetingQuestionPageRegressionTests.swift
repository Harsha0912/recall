import Foundation
import RecallKit
import RecallTestSupport
import Testing

@testable import RecallApp

@MainActor
@Test(arguments: [SettingsSection.sound, .recording])
func aPageWithAnOpenMeetingQuestionIsNotRecorded(section: SettingsSection) throws {
    let instant = ContinuousClock.now
    let meetings = MeetingController(
        preferences: [.teams: .ask],
        eligible: { true },
        save: { _, _ in },
        renew: { _, _ in true },
        endAudio: {},
        clock: { instant },
        schedulesChecks: false
    )
    let settings = SettingsModel(
        login: LoginItem(service: FakeLoginItemService()),
        dataDirectory: temporaryFolder("recall-meeting-question"),
        usage: { nil },
        handle: { _ in }
    )
    settings.present(section, state: MenuState())
    settings.meetings = meetings
    let model = SearchPanelModel()
    model.showSettings(settings, starting: false)
    try #require(OwnWindowScene.view(of: model, windowID: 9) != nil)

    let check = try #require(meetings.beginCheck())
    meetings.complete(check, signal: .possible(MeetingEndpoint(app: .teams, pid: 12)))
    let offer = try #require(meetings.status.offer)
    #expect(OwnWindowScene.view(of: model, windowID: 9) == nil)
    #expect(OwnWindowScene.view(of: model, windowID: 9, more: true) == nil)

    meetings.respond(to: offer, accept: false)
    #expect(OwnWindowScene.view(of: model, windowID: 9) != nil)
}
