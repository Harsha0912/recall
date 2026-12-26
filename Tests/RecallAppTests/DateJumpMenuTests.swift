import AppKit
import Foundation
import RecallKit
import RecallTestSupport
import SwiftUI
import Testing

@testable import RecallApp

private let noticed = Date(timeIntervalSince1970: 1_830_000_000)

private func recording(_ jump: DateJump?) -> MenuState {
    var state = MenuState()
    state.isDatabaseOpen = true
    state.lastTick = .recording
    state.dateJump = jump
    return state
}

private func keptLine(_ state: MenuState) -> RecallApp.MenuButton? {
    MenuModel.entries(for: state, now: noticed).compactMap { entry -> RecallApp.MenuButton? in
        if case .button(let button) = entry { button } else { nil }
    }.first { $0.title == "Old Recordings Kept: Check the Date…" }
}

@Test func theMenuAsksOnlyWhileAnAnswerIsNeeded() {
    #expect(keptLine(recording(nil)) == nil)
    #expect(keptLine(recording(DateJump(days: 5, since: noticed, wait: .aDay))) == nil)

    let asking = recording(DateJump(days: 365, since: noticed, wait: .anAnswer))
    #expect(keptLine(asking)?.action == .settings(.storage))
    #expect(asking.menuWarning == nil)
}

@Test func keepingEverythingHidesTheLineUntilARestartOrAnotherJump() {
    var state = recording(DateJump(days: 365, since: noticed, wait: .anAnswer))
    state.keptAfterJump = noticed
    #expect(keptLine(state) == nil)
    #expect(state.dateJump?.asks == true)

    let restarted = recording(state.dateJump)
    #expect(keptLine(restarted) != nil)

    state.dateJump?.since = noticed.addingTimeInterval(86_400)
    #expect(keptLine(state) != nil)
}

@MainActor
@Test func theQuestionNamesTheDateAndWhatWouldGo() throws {
    var calendar = Calendar(identifier: .gregorian)
    calendar.timeZone = try #require(TimeZone(identifier: "UTC"))
    let locale = Locale(identifier: "en_US")
    let reason = DateJumpNote.reason(
        DateJump(days: 365, since: noticed, wait: .anAnswer),
        today: noticed,
        calendar: calendar,
        locale: locale
    )
    #expect(reason.hasPrefix("It says December 28, 2027. That’s 365 days later than Recall"))
    let old = OldRecordings(videos: 412, sounds: 1_204, texts: 90_210, pins: 3)
    #expect(
        DateJumpNote.choice(old, locale: locale)
            == "If the date is right, Recall can delete what’s past your limits: 412 videos, "
            + "1,204 sound recordings, 90,210 texts and 3 pins."
    )
    #expect(DateJumpNote.choice(OldRecordings()).hasSuffix("there’s nothing to clean up yet."))
    #expect(!DateJumpNote.choice(nil).contains(":"))
    #expect(!DateJumpNote.mayConfirm(nil, isHeld: false, couldNotCount: false))
    #expect(DateJumpNote.mayConfirm(nil, isHeld: true, couldNotCount: false))
    #expect(DateJumpNote.mayConfirm(nil, isHeld: false, couldNotCount: true))
    #expect(DateJumpNote.mayConfirm(old, isHeld: false, couldNotCount: false))
    #expect(DateJumpNote.choice(nil, couldNotCount: true).contains("couldn’t count"))

    var restored = DateJump(days: 30, since: noticed, wait: .anAnswer)
    restored.isRestored = true
    let why = DateJumpNote.reason(restored, today: noticed, calendar: calendar, locale: locale)
    #expect(why.contains("Your history was restored") && !why.contains("switched off"))
    var some = OldRecordings(videos: 3)
    #expect(!DateJumpNote.choice(some, locale: locale).contains("Google Drive"))
    for (count, words) in [(1, "1 of these recordings is"), (2, "2 of these recordings are")] {
        some.onlyInBackup = count
        #expect(DateJumpNote.choice(some, locale: locale).contains("\(words) only in your Google"))
    }
}

@MainActor
@Test(
    .enabled(if: ProcessInfo.processInfo.environment["RECALL_DATE_PICTURE"] != nil),
    .timeLimit(.minutes(1))
)
func theQuestionDrawsOffscreen() async throws {
    let folder = URL(
        fileURLWithPath: try #require(ProcessInfo.processInfo.environment["RECALL_DATE_PICTURE"])
    )
    let state = recording(DateJump(days: 365, since: noticed, wait: .anAnswer))
    let model = SettingsModel(
        login: LoginItem(service: FakeLoginItemService(afterRegister: .enabled)),
        dataDirectory: folder.appendingPathComponent("data"),
        usage: { nil },
        handle: { _ in }
    )
    model.oldRecordings = {
        OldRecordings(videos: 412, sounds: 1_204, texts: 90_210, pins: 3)
    }
    model.present(.storage, state: state)
    let size = NSSize(width: 820, height: 600)
    let host = NSHostingView(
        rootView: SettingsView(model: model)
            .frame(width: size.width, height: size.height)
            .background(Color(nsColor: .windowBackgroundColor))
    )
    host.frame = NSRect(origin: .zero, size: size)
    for _ in 0..<5 {
        host.layoutSubtreeIfNeeded()
        try await Task.sleep(for: .milliseconds(200))
    }
    let bitmap = try #require(host.bitmapImageRepForCachingDisplay(in: host.bounds))
    host.cacheDisplay(in: host.bounds, to: bitmap)
    let picture = try #require(
        bitmap.representation(using: .jpeg, properties: [.compressionFactor: 0.6])
    )
    try picture.write(to: folder.appendingPathComponent("question.jpg"))
}
