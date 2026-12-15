import Foundation
import RecallCore
import RecallKit

enum MenuModel {
    static let deleteChoices = [5, 15, 60, RecentDuration.minutesPerDay]
    static let pauseChoices = [(15, "15 minutes"), (60, "1 hour")]
    static let hotKeyPauseMinutes = 60

    static func entries(for state: MenuState, now: Date = .now) -> [MenuEntry] {
        var entries = header(state)
        entries.append(
            .button(
                MenuButton(
                    title: "Open search…",
                    action: .openSearchPage,
                    isEnabled: !state.isAway && !state.isAsleep && state.openFailure == nil,
                    shortcut: state.searchHotKey
                )
            )
        )
        if let issue = state.searchShortcutIssue { entries.append(.info(issue)) }
        entries.append(
            .button(
                MenuButton(
                    title: "Copy context for Claude",
                    action: .copyContext,
                    isEnabled: state.isDatabaseOpen,
                    shortcut: state.contextHotKey
                )
            )
        )
        entries.append(
            .button(
                MenuButton(
                    title: "Pin this window",
                    action: .pinFrontWindow,
                    isEnabled: state.isDatabaseOpen,
                    shortcut: state.pinHotKey
                )
            )
        )
        if let app = state.frontApp {
            entries.append(button("Hide \(app.name) from Claude", .hideFromClaude(app)))
        }
        entries.append(button("Connect to Claude Code…", .connectClaude))
        if let line = state.claudeLine {
            entries.append(.info(line))
        }
        entries.append(.separator)
        entries += switches(state)
        entries.append(.separator)
        entries.append(.submenu("Delete recent", deleteItems(state)))
        if !state.sourceLines.isEmpty {
            entries.append(.separator)
            entries += state.sourceLines.map { MenuEntry.info($0) }
        }
        entries.append(.separator)
        entries += [
            .submenu("Settings", settings(state, now: now)),
            .separator,
            button("Quit Recall", .quit),
        ]
        return entries
    }

    private static func settings(_ state: MenuState, now: Date) -> [MenuEntry] {
        var entries: [MenuEntry] = [
            button("AI Apps…", .openAIApps),
            button("Unverified browser audio…", .browserAudioSettings),
            .loginItem,
            button("Request permissions…", .requestPermissions),
            button("Open Accessibility Settings…", .openAccessibilitySettings),
            button("Open data folder", .openDataFolder),
        ]
        if let drive = state.googleDrive {
            entries.append(
                .button(
                    MenuButton(
                        title: "Keep old video and audio on Google Drive",
                        action: .toggleGoogleDrive,
                        isChecked: drive.isOn
                    )
                )
            )
            if drive.needsSignIn {
                entries.append(button("Sign in to Google Drive again…", .signInToGoogleDrive))
            }
            if let note = drive.note { entries.append(.info(note)) }
        }
        if let updates = state.updates {
            entries.append(.separator)
            entries += updateItems(updates, state: state, now: now)
        }
        return entries
    }

    private static func updateItems(
        _ updates: UpdateMenuState,
        state: MenuState,
        now: Date
    ) -> [MenuEntry] {
        let status = updates.availability(in: state)
        var entries: [MenuEntry] = [
            .button(
                MenuButton(
                    title: "Update Now",
                    action: .updateNow(updates.id),
                    isEnabled: status == .ready && !updates.isChecking
                )
            )
        ]
        let statusLine: String? =
            switch status {
            case .ready: nil
            case .call: "Update deferred until call mode is off"
            case .unsafeCapture: "Update deferred until capture is safe"
            case .paused: "Update deferred until recording resumes"
            case .uncertain: "Update unavailable until Recall can check safely"
            case .busy: "Updater busy. Try again in a moment."
            }
        if updates.isChecking {
            entries.append(.info("Checking for updates…"))
        } else if let statusLine {
            entries.append(.info(statusLine))
        }
        let revision = updates.candidateRevision
        if revision.wholeMatch(of: /[0-9a-f]{40}/) != nil {
            entries.append(.info("Candidate revision \(revision.prefix(8))"))
        }
        if updates.nextCheck <= now {
            entries.append(.info("Daily update check due"))
        } else {
            let relative = RelativeDateTimeFormatter().localizedString(
                for: updates.nextCheck,
                relativeTo: now
            )
            entries.append(.info("Next daily update check \(relative)"))
        }
        return entries
    }

    private static func header(_ state: MenuState) -> [MenuEntry] {
        var entries: [MenuEntry] = [
            .info("Recall \(RecallVersion.current)\(state.buildStamp?.suffix ?? "")"),
            .info(state.stateLine),
        ]
        if let today = state.today {
            entries.append(.info(today.line))
        } else if let count = state.momentCount {
            entries.append(.info("\(count) moments saved"))
        }
        if let records = state.recordsPrivateWindows {
            entries.append(
                .info(records ? "Private windows: recorded" : "Private windows: left out")
            )
        }
        if state.openFailure != nil {
            entries.append(button("Retry", .retry))
        }
        return entries
    }

    private static func switches(_ state: MenuState) -> [MenuEntry] {
        var entries: [MenuEntry] = []
        if state.control.paused {
            entries.append(
                .button(
                    MenuButton(
                        title: "Resume recording",
                        action: .control(.resume),
                        shortcut: state.pauseHotKey
                    )
                )
            )
        } else {
            entries.append(
                .button(
                    MenuButton(title: "Pause recording", action: .control(.pause))
                )
            )
            let timed = pauseChoices.map { minutes, title in
                MenuEntry.button(
                    MenuButton(
                        title: title,
                        action: .control(.pauseFor(minutes: minutes)),
                        shortcut: minutes == hotKeyPauseMinutes ? state.pauseHotKey : nil
                    )
                )
            }
            entries.append(.submenu("Pause for", timed))
        }
        entries.append(
            .button(
                MenuButton(
                    title: "Call mode (record system audio)",
                    action: .control(.toggleCallMode),
                    isChecked: state.control.callMode
                )
            )
        )
        entries.append(
            .button(
                MenuButton(
                    title: "Visual record (off means text only)",
                    action: .control(.toggleVisualRecord),
                    isChecked: state.control.visualRecordEnabled
                )
            )
        )
        entries.append(
            .button(
                MenuButton(
                    title: "Local server (search page)",
                    action: .toggleLocalServer,
                    isChecked: state.isServerEnabled
                )
            )
        )
        return entries
    }

    private static func deleteItems(_ state: MenuState) -> [MenuEntry] {
        deleteChoices.map { minutes in
            .button(
                MenuButton(
                    title: "Last \(RecentDuration.phrase(minutes: minutes))…",
                    action: .deleteLast(minutes: minutes),
                    isEnabled: state.isDatabaseOpen
                )
            )
        }
    }

    private static func button(_ title: String, _ action: MenuAction) -> MenuEntry {
        .button(MenuButton(title: title, action: action))
    }
}
