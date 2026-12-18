struct StatusIconModel: Equatable {
    enum Glyph: String, CaseIterable {
        case starting
        case recording
        case paused
        case away
        case needsPermission
        case error
    }

    var glyph: Glyph
    var showsCallMark: Bool
    var tooltip: String

    static let callMarkSymbol = "phone.fill"

    init(glyph: Glyph, showsCallMark: Bool, tooltip: String) {
        self.glyph = glyph
        self.showsCallMark = showsCallMark
        self.tooltip = tooltip
    }

    init(state: MenuState) {
        let (glyph, words) = Self.picture(for: state.phase)
        let callMode = state.control.callMode && !state.isAsleep
        self.init(
            glyph: glyph,
            showsCallMark: callMode,
            tooltip: callMode
                ? words + " " + (state.systemAudioWarning ?? "Call mode is on.") : words
        )
    }

    private static func picture(for phase: MenuState.Phase) -> (Glyph, String) {
        switch phase {
        case .starting:
            (.starting, "Recall is starting.")
        case .recording:
            (.recording, "Recall is recording.")
        case .paused(nil):
            (.paused, "Recall is paused.")
        case .paused(let until?):
            (.paused, "Recall is paused until \(MenuState.time(until)).")
        case .asleep:
            (.paused, "Recall is paused while the Mac is asleep.")
        case .away:
            (.away, "Recall is paused while the screen is locked.")
        case .needsPermission:
            (.needsPermission, "Recall needs the Accessibility permission.")
        case .upgrading(let progress):
            (.starting, "Recall is upgrading its database, \(progress.percent)% done.")
        case .error(let message):
            (.error, "Recall stopped: \(message)")
        case .diskPaused:
            (.paused, "Recall is paused because the disk is almost full.")
        }
    }
}
