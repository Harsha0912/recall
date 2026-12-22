import Foundation
import RecallCore
@testable import RecallKit
import Testing

@testable import RecallApp

struct AppUpdateSettingsTests {
    private let now = Date(timeIntervalSince1970: 1_700_000_000)
    private let header = MenuEntry.info("Recall \(RecallVersion.current)")
    private let updateActions: [MenuAction] = [
        .checkForUpdates, .updateAppNow, .cancelAppUpdate, .setUpdateConsent(.undecided),
        .setUpdateConsent(.off), .setUpdateConsent(.notify), .setUpdateConsent(.automatic),
    ]

    private func state(_ update: AppUpdateMenuState?) -> MenuState {
        var state = MenuState()
        state.buildStamp = nil
        state.isDatabaseOpen = true
        state.lastTick = .recording
        state.appUpdate = update
        return state
    }

    private func ready(
        _ consent: UpdateConsent,
        canCheck: Bool = true,
        pending: String? = nil,
        held: [UpdateHolds.Reason] = [],
        allowsAutomatic: Bool = true
    ) -> AppUpdateMenuState {
        AppUpdateMenuState(
            availability: .ready(
                feed: URL(string: "https://updates.example.com/feed.xml")
                    ?? URL(fileURLWithPath: "/")
            ),
            consent: consent,
            canCheck: canCheck,
            pendingVersion: pending,
            heldBy: held,
            allowsAutomatic: allowsAutomatic
        )
    }

    private func buttons(_ entries: [MenuEntry]) -> [MenuButton] {
        entries.compactMap { if case .button(let item) = $0 { item } else { nil } }
    }

    private func general(_ update: AppUpdateMenuState?) -> [MenuEntry] {
        SettingsSection.general.entries(for: state(update), now: now)
    }

    private func menu(_ state: MenuState) -> [MenuButton] {
        buttons(MenuModel.entries(for: state, now: now))
    }

    private func choice(_ consent: UpdateConsent, checked: Bool) -> MenuEntry {
        .button(
            MenuButton(
                title: consent.settingsTitle,
                action: .setUpdateConsent(consent),
                isChecked: checked
            )
        )
    }

    @Test func withoutAnUpdaterSettingsAndMenuStayAsBefore() {
        #expect(general(nil) == [header])
        #expect(!menu(state(nil)).contains { updateActions.contains($0.action) })
    }

    @Test func unavailableBuildsExplainWhyAndOfferNoControls() {
        let reasons: [UpdateAvailability.Reason] = [
            .notConfigured, .verificationBuild, .notAnApp, .testRun, .failedToStart,
            .unsafeConfiguration, .attendedChannel, .translocated,
        ]
        for reason in reasons {
            let update = AppUpdateMenuState(
                availability: .unavailable(reason),
                consent: .automatic,
                canCheck: true,
                pendingVersion: "2.0"
            )

            let next = reason.nextStep.map { [MenuEntry.info($0)] } ?? []
            #expect(general(update) == [header, .info(reason.settingsExplanation)] + next)
            #expect(!menu(state(update)).contains { updateActions.contains($0.action) })
        }
        #expect(reasons.allSatisfy { !$0.explanation.isEmpty })
    }

    @Test func firstRunAsksWithNothingChosenAndCheckAvailable() {
        #expect(
            general(ready(.undecided)) == [
                header,
                .info(
                    "Automatic updates are off. Choose below if you want Recall to check for updates. Nothing changes until you choose."
                ),
                choice(.off, checked: false),
                choice(.notify, checked: false),
                choice(.automatic, checked: false),
                .button(MenuButton(title: "Update Now", action: .updateAppNow)),
                .button(MenuButton(title: "Check for Updates…", action: .checkForUpdates)),
            ]
        )
    }

    @Test func savedChoiceIsTheOnlyOneChecked() {
        for consent in [UpdateConsent.off, .notify, .automatic] {
            let entries = general(ready(consent))
            let checked = buttons(entries).filter(\.isChecked).map(\.action)

            #expect(checked == [.setUpdateConsent(consent)])
            #expect(entries[1] == .info(ready(consent).statusLine))
        }
    }

    @Test func choiceTitlesAndLinesStayPlain() {
        #expect(UpdateConsent.off.settingsTitle == "Don’t Check Automatically")
        #expect(UpdateConsent.notify.settingsTitle == "Check Daily and Ask Before Installing")
        #expect(UpdateConsent.automatic.settingsTitle == "Install Updates Automatically")
        #expect(ready(.off).statusLine == "Recall checks for updates only when you ask.")
        #expect(
            ready(.notify).statusLine == "Recall checks once a day and asks before installing."
        )
        #expect(
            ready(.automatic).statusLine
                == "Recall checks once a day and installs updates when you take a short break. Your other apps stay open. Open text connections can keep using the previous version. Screen image connections may need to reconnect."
        )
    }

    @Test func menuInvitesAChoiceOnlyWhileUndecided() {
        let invite = MenuButton(title: "Choose How Recall Updates…", action: .settings(.general))
        #expect(menu(state(ready(.undecided))).contains(invite))
        for consent in [UpdateConsent.off, .notify, .automatic] {
            #expect(!menu(state(ready(consent))).contains { $0.title == invite.title })
        }
        var locked = state(ready(.undecided))
        locked.isAway = true
        #expect(menu(locked).first { $0.title == invite.title }?.isEnabled == false)
        let unavailable = AppUpdateMenuState(
            availability: .unavailable(.notConfigured),
            consent: .undecided,
            canCheck: false
        )
        #expect(!menu(state(unavailable)).contains { $0.title == invite.title })
    }

    @Test func menuShowsTheWaitAboveUpdateNowAndAQuietOffer() {
        var waiting = ready(.notify)
        waiting.waiting = .restartChoice
        let entries = MenuModel.entries(for: state(waiting), now: now)
        let update = entries.firstIndex(
            of: .button(MenuButton(title: "Update Now", action: .updateAppNow))
        )
        #expect(update != nil)
        if let update {
            #expect(entries[update - 1] == .info(UpdateWait.restartChoice.explanation))
        }
        #expect(general(waiting).contains(.info(UpdateWait.restartChoice.explanation)))

        var offered = ready(.notify)
        offered.offeredVersion = "2.2"
        let shown = MenuModel.entries(for: state(offered), now: now)
        #expect(shown.contains(.info("Recall 2.2 is available.")))
        #expect(menu(state(offered)).filter { $0.action == .updateAppNow }.count == 1)
        #expect(menu(state(offered)).filter { $0.action == .checkForUpdates }.count == 1)
        offered.pendingVersion = "2.2"
        let pending = MenuModel.entries(for: state(offered), now: now)
        #expect(pending.contains(.info("Recall 2.2 is ready to install.")))
        #expect(!pending.contains(.info("Recall 2.2 is available.")))
    }

    @Test func checkIsDisabledWhileTheUpdaterIsBusyOrTheScreenIsLocked() {
        let busy = buttons(general(ready(.notify, canCheck: false)))
        #expect(busy.first { $0.action == .checkForUpdates }?.isEnabled == false)

        var locked = state(ready(.notify))
        locked.isAway = true
        let settings = buttons(SettingsSection.general.entries(for: locked, now: now))
        #expect(settings.first { $0.action == .checkForUpdates }?.isEnabled == false)
        #expect(settings.first { $0.action == .updateAppNow }?.isEnabled == false)
        #expect(menu(locked).first { $0.action == .updateAppNow }?.isEnabled == false)
        #expect(menu(locked).first { $0.action == .checkForUpdates }?.isEnabled == false)
    }

    @Test func downloadedUpdateOffersRestartAndSaysWhatItIsWaitingFor() {
        let entries = general(
            ready(.automatic, pending: "2.1", held: [.recording, .clientRequest, .recording])
        )

        #expect(entries[1] == .info("Recall 2.1 is ready to install."))
        #expect(
            Array(entries.suffix(3)) == [
                .info(
                    "Waiting until the current moment is saved and an AI app request finishes before restarting."
                ),
                .button(MenuButton(title: "Update Now", action: .updateAppNow)),
                .button(MenuButton(title: "Check for Updates…", action: .checkForUpdates)),
            ]
        )
    }

    @Test func idleAutomaticUpdateSaysWhenItRestarts() {
        #expect(
            ready(.automatic, pending: "2.1").waitLine
                == "Recall will restart to finish when it’s idle, or when you quit it."
        )
        #expect(ready(.notify, pending: "2.1").waitLine == nil)
        #expect(UpdateHolds.Reason.userInteraction.settingsPhrase == "an open Recall dialog closes")
        #expect(UpdateHolds.Reason.onboarding.settingsPhrase == "setup finishes")
    }

    @Test func buildThatCannotInstallAutomaticallyHidesThatChoice() {
        let choices = buttons(general(ready(.notify, allowsAutomatic: false))).compactMap(
            \.updateConsent
        )
        #expect(choices == [.off, .notify])

        let kept = general(ready(.automatic, allowsAutomatic: false))
        #expect(kept[1] == .info("Recall checks once a day and asks before installing."))
        #expect(kept.contains(choice(.automatic, checked: true)))
        #expect(
            kept.contains(
                .info("This build asks before installing, so Recall will ask you first.")
            )
        )
        #expect(ready(.automatic, pending: "2.1", allowsAutomatic: false).waitLine == nil)
    }

    @Test func menuOffersOneInstallActionAndKeepsTheStandardCheck() {
        for item in [ready(.off), ready(.off, pending: "2.1"), ready(.automatic)] {
            let titles = menu(state(item)).map(\.title)
            let update = titles.firstIndex(of: "Update Now")
            let check = titles.firstIndex(of: "Check for Updates…")
            let settings = titles.firstIndex(of: "Settings…")
            #expect(update != nil && check != nil && settings != nil)
            if let update, let check, let settings { #expect(update < check && check < settings) }
            #expect(titles.filter { $0 == "Update Now" }.count == 1)
            #expect(titles.filter { $0 == "Check for Updates…" }.count == 1)
            #expect(!titles.contains("Restart to Update"))
        }
        var unsigned = ready(.off)
        unsigned.mayUpdateNow = false
        let fallback = menu(state(unsigned))
        #expect(!fallback.contains { $0.action == .updateAppNow })
        #expect(fallback.contains { $0.action == .checkForUpdates })
        #expect(
            MenuModel.entries(for: state(unsigned), now: now).contains(
                .info(UpdateNowResult.notSigned.line)
            )
        )
    }

    @Test func trialChannelItemsStayWhenPublicUpdatesAreUnavailable() {
        var trial = state(
            AppUpdateMenuState(
                availability: .unavailable(.verificationBuild),
                consent: .undecided,
                canCheck: false
            )
        )
        let id = UUID()
        trial.buildStamp = AppBuildStamp(
            revision: nil,
            verificationRevision: String(repeating: "1234abcd", count: 5)
        )
        trial.updates = UpdateMenuState(
            id: id,
            candidateRevision: String(repeating: "5678efab", count: 5),
            nextCheck: now
        )

        let entries = SettingsSection.general.entries(for: trial, now: now)

        #expect(buttons(entries).map(\.action) == [.updateNow(id)])
        #expect(entries.last == .info(UpdateAvailability.Reason.verificationBuild.explanation))
    }

    @Test func settingsWindowGroupsChoicesIntoOneControl() {
        let entries = general(ready(.notify))
        let rows = SettingsRow.group(entries)

        #expect(
            rows == [
                .entry(header),
                .entry(entries[1]),
                .updateChoice([
                    MenuButton(
                        title: UpdateConsent.off.settingsTitle,
                        action: .setUpdateConsent(.off)
                    ),
                    MenuButton(
                        title: UpdateConsent.notify.settingsTitle,
                        action: .setUpdateConsent(.notify),
                        isChecked: true
                    ),
                    MenuButton(
                        title: UpdateConsent.automatic.settingsTitle,
                        action: .setUpdateConsent(.automatic)
                    ),
                ]),
                .entry(.button(MenuButton(title: "Update Now", action: .updateAppNow))),
                .entry(.button(MenuButton(title: "Check for Updates…", action: .checkForUpdates))),
            ]
        )
        #expect(SettingsRow.group(general(nil)) == [.entry(header)])
    }
}
