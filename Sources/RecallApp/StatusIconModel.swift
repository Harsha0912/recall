/// Which picture the menu bar shows, and what its tooltip says.
///
/// Each state has its own SF Symbol shape, not only its own color, so you
/// can tell them apart at a glance, in a screenshot, and with color
/// blindness. The symbols are template images, so macOS tints them to
/// match a light or dark menu bar.
struct StatusIconModel: Equatable {
    /// The SF Symbol name for the main picture.
    var symbolName: String
    /// True when call mode is on. The icon then gets a small phone next to it.
    var showsCallMark: Bool
    /// The tooltip and VoiceOver text, in words.
    var tooltip: String

    /// The small mark drawn next to the main symbol while call mode is on.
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
        case .error(let message):
            ("xmark.octagon", "Recall stopped: \(message)")
        }
    }
}
