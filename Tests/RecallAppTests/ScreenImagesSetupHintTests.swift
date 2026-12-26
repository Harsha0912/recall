import Testing

@testable import RecallApp

struct ScreenImagesSetupHintTests {
    private func entries(_ shown: VisualSharingState, offered: Bool = true) -> [MenuEntry] {
        var state = MenuState()
        state.screenImagesOffered = offered
        state.screenImages = shown
        return SettingsSection.aiApps.entries(for: state)
    }

    private func lines(_ entries: [MenuEntry]) -> [String] {
        entries.compactMap { entry in
            if case .info(let text) = entry { return text }
            return nil
        }
    }

    private func actions(_ entries: [MenuEntry]) -> [MenuAction] {
        entries.compactMap { entry in
            if case .button(let button) = entry { return button.action }
            return nil
        }
    }

    @Test func theHintNamesTheRecordingSettingsWithoutTurningAnythingOn() {
        let hint = SettingsSection.screenImagesSetup
        #expect(hint.contains("Save Screen Video"))
        #expect(hint.contains("such as Steady Video Sampling"))
        #expect(hint.contains("Recording"))
        #expect(hint.contains("can’t be shared"))
        #expect(
            hint
                == "Images don’t work yet: AI apps only get text from Recall. Allow only what "
                + "you want to share. Recall keeps your choice, and it takes effect with a later "
                + "update. "
                + "Connected apps can request recorded screens or a close-up. Use Manage to grant "
                + "full image access without prompts. Otherwise you review each request. For new "
                + "images, turn on Save Screen Video and a sampling mode such as Steady Video Sampling "
                + "in Recording. Screens recorded without them can’t be shared."
        )
        #expect(!hint.contains("Without an Address"))
        for shown in [VisualSharingState.off, .on, .unavailable("Recall’s data isn’t open.")] {
            let listed = entries(shown)
            #expect(lines(listed).filter { $0 == hint }.count == 1)
            #expect(actions(listed).filter { $0 == .toggleScreenImages }.count == 1)
            #expect(
                !actions(listed).contains {
                    if case .control = $0 { return true }
                    return false
                }
            )
        }
    }

    @Test func aRefusalReasonStaysFirstAndAHiddenSwitchHasNoHint() {
        let reason = VisualSharingUnavailable.stillOpening.description
        let listed = lines(entries(.unavailable(reason)))
        let first = listed.firstIndex(of: reason)
        let hint = listed.firstIndex(of: SettingsSection.screenImagesSetup)
        #expect(first != nil && hint != nil)
        #expect((first ?? .max) < (hint ?? .min))
        #expect(
            lines(entries(.off, offered: false)).contains(SettingsSection.screenImagesSetup)
                == false
        )
        #expect(lines(entries(.unavailable(reason), offered: false)).contains(reason) == false)
    }
}
