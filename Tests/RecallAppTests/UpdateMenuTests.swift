import Foundation
import RecallCore
@testable import RecallKit
import Testing

@testable import RecallApp

struct UpdateMenuTests {
    private let offerID = UUID()
    private let installed = String(repeating: "1234abcd", count: 5)
    private let candidate = String(repeating: "5678efab", count: 5)
    private let now = Date(timeIntervalSince1970: 1_700_000_000)

    private var recordingState: MenuState {
        var state = MenuState()
        state.isDatabaseOpen = true
        state.lastTick = .recording
        state.buildStamp = AppBuildStamp(revision: nil, verificationRevision: installed)
        state.updates = UpdateMenuState(id: offerID, candidateRevision: candidate, nextCheck: now)
        return state
    }

    private func settingsItems(in entries: [MenuEntry]) throws -> [MenuEntry] {
        let submenu = entries.compactMap { entry -> [MenuEntry]? in
            guard case .submenu("Settings", let items) = entry else { return nil }
            return items
        }.first
        return try #require(submenu)
    }

    private func expectDisabled(_ state: MenuState, with line: String) throws {
        let settings = try settingsItems(in: MenuModel.entries(for: state, now: now))
        #expect(
            settings.contains(
                .button(
                    MenuButton(title: "Update Now", action: .updateNow(offerID), isEnabled: false)
                )
            )
        )
        #expect(settings.contains(.info(line)))
    }

    @Test func settingsWithoutSupervisorKeepTheExistingItems() throws {
        var state = recordingState
        state.updates = nil
        state.googleDrive = GoogleDriveStatus(isOn: true, needsSignIn: true, note: "Drive is full.")

        let settings = try settingsItems(in: MenuModel.entries(for: state, now: now))

        #expect(
            settings == [
                .button(MenuButton(title: "AI Apps…", action: .openAIApps)),
                .button(
                    MenuButton(title: "Unverified browser audio…", action: .browserAudioSettings)
                ),
                .loginItem,
                .button(MenuButton(title: "Request permissions…", action: .requestPermissions)),
                .button(
                    MenuButton(
                        title: "Open Accessibility Settings…",
                        action: .openAccessibilitySettings
                    )
                ),
                .button(MenuButton(title: "Open data folder", action: .openDataFolder)),
                .button(
                    MenuButton(
                        title: "Keep old video and audio on Google Drive",
                        action: .toggleGoogleDrive,
                        isChecked: true
                    )
                ),
                .button(
                    MenuButton(
                        title: "Sign in to Google Drive again…",
                        action: .signInToGoogleDrive
                    )
                ),
                .info("Drive is full."),
            ]
        )
    }

    @Test func settingsShowTheCandidateAndNextCheckWhileTheHeaderShowsTheInstalledRevision() throws
    {
        var state = recordingState
        state.googleDrive = GoogleDriveStatus(isOn: true, note: "Drive is full.")
        state.updates = UpdateMenuState(
            id: offerID,
            candidateRevision: candidate,
            nextCheck: now.addingTimeInterval(6 * 60 * 60)
        )

        let entries = MenuModel.entries(for: state, now: now)
        let settings = try settingsItems(in: entries)
        let relative = RelativeDateTimeFormatter().localizedString(fromTimeInterval: 6 * 60 * 60)

        #expect(
            entries.first == .info("Recall \(RecallVersion.current) (verification only, 1234abcd)")
        )
        #expect(
            settings.contains(.button(MenuButton(title: "Update Now", action: .updateNow(offerID))))
        )
        #expect(settings.contains(.info("Candidate revision 5678efab")))
        #expect(settings.contains(.info("Next daily update check \(relative)")))
        #expect(settings.contains(.info("Drive is full.")))
    }

    @Test(arguments: [
        "abcdef12",
        String(repeating: "a", count: 39) + "G",
        String(repeating: "a", count: 39) + "F",
        String(repeating: "a", count: 40) + "\n",
        String(repeating: "a", count: 39) + "ａ",
    ])
    func settingsOmitInvalidCandidateRevisions(_ revision: String) throws {
        var state = recordingState
        state.updates = UpdateMenuState(id: offerID, candidateRevision: revision, nextCheck: now)

        let settings = try settingsItems(in: MenuModel.entries(for: state, now: now))

        #expect(
            settings.contains(
                .button(
                    MenuButton(title: "Update Now", action: .updateNow(offerID), isEnabled: false)
                )
            )
        )
        #expect(
            !settings.contains { entry in
                guard case .info(let line) = entry else { return false }
                return line.hasPrefix("Candidate revision")
            }
        )
    }

    @Test func anUpdateInProgressDisablesTheActionAndAnElapsedDailyCheckShowsAsDue() throws {
        var state = recordingState
        state.updates = UpdateMenuState(
            id: offerID,
            candidateRevision: candidate,
            nextCheck: now.addingTimeInterval(-60),
            isChecking: true
        )

        try expectDisabled(state, with: "Checking for updates…")
        let settings = try settingsItems(in: MenuModel.entries(for: state, now: now))
        #expect(settings.contains(.info("Daily update check due")))
    }

    @Test(arguments: [
        (UpdateMenuState.Status.call, "Update deferred until call mode is off"),
        (.unsafeCapture, "Update deferred until capture is safe"),
        (.paused, "Update deferred until recording resumes"),
        (.busy, "Updater busy. Try again in a moment."),
        (.uncertain, "Update unavailable until Recall can check safely"),
    ])
    func supervisorDeferralsDisableTheAction(_ status: UpdateMenuState.Status, _ line: String)
        throws
    {
        var state = recordingState
        state.updates?.status = status
        try expectDisabled(state, with: line)
    }

    @Test func pauseAndCallModeBlockAnOtherwiseReadyUpdate() throws {
        var state = recordingState
        state.control.paused = true
        try expectDisabled(state, with: "Update deferred until recording resumes")

        state.control.paused = false
        state.control.callMode = true
        try expectDisabled(state, with: "Update deferred until call mode is off")
    }

    @Test func updateNowRequiresAnOpenDatabaseAndActiveRecording() throws {
        let unavailable = "Update unavailable until Recall can check safely"
        var state = recordingState
        state.control.screenAway = true
        try expectDisabled(state, with: "Update deferred until capture is safe")

        state = recordingState
        state.isDatabaseOpen = false
        try expectDisabled(state, with: unavailable)

        state = recordingState
        state.isAway = true
        try expectDisabled(state, with: unavailable)

        state = recordingState
        state.isAsleep = true
        try expectDisabled(state, with: unavailable)

        state = recordingState
        state.lastTick = .needsPermission
        try expectDisabled(state, with: unavailable)
    }
}
