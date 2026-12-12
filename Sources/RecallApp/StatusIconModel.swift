struct StatusIconModel: Equatable {
    var symbolName: String
    var showsCallMark: Bool
    var tooltip: String

    static let callMarkSymbol = "phone.fill"

    init(symbolName: String, showsCallMark: Bool, tooltip: String) {
        self.symbolName = symbolName
        self.showsCallMark = showsCallMark
        self.tooltip = tooltip
    }

    init(state: MenuState) {
        let (symbol, words) = Self.picture(for: state.phase)
        let callMode = state.control.callMode
        self.init(
            symbolName: symbol,
            showsCallMark: callMode,
            tooltip: callMode ? words + " Call mode is on: system audio records too." : words
        )
    }

    private static func picture(for phase: MenuState.Phase) -> (String, String) {
        switch phase {
        case .starting:
            ("clock.arrow.circlepath", "Recall is starting.")
        case .recording:
            ("record.circle", "Recall is recording.")
        case .paused(nil):
            ("pause.circle", "Recall is paused.")
        case .paused(let until?):
            ("pause.circle", "Recall is paused until \(MenuState.time(until)).")
        case .away:
            ("lock.circle", "Recall is paused while the screen is locked.")
        case .needsPermission:
            ("exclamationmark.triangle", "Recall needs the Accessibility permission.")
        case .upgrading(let progress):
            (
                "clock.arrow.circlepath",
                "Recall is upgrading its database, \(progress.percent)% done."
            )
        case .error(let message):
            ("xmark.octagon", "Recall stopped: \(message)")
        }
    }
}
