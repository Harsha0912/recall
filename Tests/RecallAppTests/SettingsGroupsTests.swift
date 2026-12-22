import RecallCore
import RecallKit
import Testing

@testable import RecallApp

@Test func theVersionIsAValueAndUpdateSentencesAreANoteBelowIt() {
    var state = MenuState()
    state.appUpdate = AppUpdateMenuState(
        availability: .unavailable(.notConfigured),
        consent: .undecided,
        canCheck: false
    )
    let section = SettingsSection.general
    let groups = section.groups(section.entries(for: state))
    #expect(groups.count == 1)
    #expect(groups.first?.rows == [.value("Version", "\(RecallVersion.current)")])
    let note = groups.first?.footer ?? ""
    #expect(note.contains("can’t update itself"))
    #expect(note.contains("release notes"))
    #expect(!note.lowercased().contains("signed"))
}

@Test func updateChoicesStayInTheGeneralGroup() {
    var state = MenuState()
    state.appUpdate = AppUpdateMenuState(
        availability: .unavailable(.failedToStart),
        consent: .off,
        canCheck: false
    )
    let section = SettingsSection.general
    let plain = section.groups([
        .info("Recall 1.0.0"), .info("Status"),
        .button(MenuButton(title: "Check for Updates…", action: .checkForUpdates)),
    ])
    #expect(
        plain.first?.rows == [
            .value("Version", "1.0.0"), .entry(.info("Status")),
            .entry(.button(MenuButton(title: "Check for Updates…", action: .checkForUpdates))),
        ]
    )
    #expect(plain.first?.footer == nil)
}

@Test func everyRecordingLineIsStillShownBesideTheSwitchItExplains() {
    var state = MenuState()
    state.recordsPrivateWindows = true
    let section = SettingsSection.recording
    let entries = section.entries(for: state)
    let groups = section.groups(entries)
    #expect(groups.map(\.title) == [nil, nil, "Trials"])
    var shown: [String] = groups.compactMap(\.footer)
    var switches: [MenuAction] = []
    for row in groups.flatMap(\.rows) {
        switch row {
        case .toggle(let item, let note):
            switches.append(item.action)
            if let note { shown.append(note) }
        case .value(let name, let value): shown.append("\(name) \(value.lowercased())")
        case .entry(.info(let text)): shown.append(text)
        default: break
        }
    }
    for case .info(let text) in entries { #expect(shown.contains(text), "\(text)") }
    #expect(
        switches == [
            .control(.toggleCallMode), .control(.toggleVisualRecord),
            .control(.toggleSteadySampling), .control(.toggleKeepUnreadAddressLocally),
        ]
    )
    #expect(shown.contains { $0.contains("Get their consent first") })
    #expect(shown.contains { $0.contains("may save sites you excluded") })
}

@Test func diagnosticsReadAsNamesAndValues() {
    let groups = SettingsSection.diagnostics.groups([
        .info("Recording"), .info("Screen text: recording, 3 moments"),
        .info("An old database copy may still contain deleted history."),
    ])
    #expect(
        groups.first?.rows == [
            .entry(.info("Recording")), .value("Screen text", "Recording, 3 moments"),
            .entry(.info("An old database copy may still contain deleted history.")),
        ]
    )
}

@Test func storageSaysHowToRemoveEverythingNextToTheFolder() {
    let section = SettingsSection.storage
    let note = section.groups(section.entries(for: MenuState())).first?.footer ?? ""
    for part in [
        "open the data folder", "Close connected apps", "stop other Recall commands",
        "Quit & Close AI Connections", "Once Recall quits", "Trash", "Other copies may remain",
    ] {
        #expect(note.contains(part), "\(part)")
    }
}

@Test func hidingSaysWhichScreensItCoversBeforeYouChoose() throws {
    let app = FrontApp(name: "Notes", bundleID: "com.example.notes")
    #expect(AppHideDuration.groups.flatMap(\.choices) == AppHideDuration.allCases)
    #expect(AppHideDuration.groups.map(\.title) == ["New screens only", "Old and new screens"])
    #expect(AppHideDuration.groups.last?.choices == [.always])
    for timed in [AppHideDuration.fifteenMinutes, .oneHour, .untilTomorrow] {
        let detail = app.hideDetail(timed)
        #expect(detail.contains("can’t see new screens from Notes"))
        #expect(detail.contains("even after it ends"))
        #expect(detail.contains("can still see older ones"))
        #expect(detail.contains("Recall keeps recording"))
        #expect(detail.contains("audio transcripts"))
    }
    let always = app.hideDetail(.always)
    #expect(always.contains("old or new screens"))
    #expect(always.contains("If you remove this later, they can see older screens again"))
    let removed = app.hideDetail(nil)
    #expect(removed.contains("including older ones"))
    #expect(removed.contains("Screens hidden for a set time stay hidden"))
    let note = FrontApp.hiddenAppsNote
    for part in [
        "next request", "recall search, recall context and the full-token API",
        "Recall still records", "audio transcripts", "stay hidden for good", "midnight",
        "shorten or remove Always",
    ] {
        #expect(note.contains(part), "\(part)")
    }
}
