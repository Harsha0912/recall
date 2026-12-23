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
        let (shape, picture) = Self.picture(for: state)
        let videoIsLost = state.control.videoIsUnknown
        let glyph = shape == .recording && videoIsLost ? .needsPermission : shape
        let words =
            switch shape {
            case .paused where state.control.pauseIsUnsaved:
                String(picture.dropLast())
                    + ", but the pause isn’t saved. A restart may not keep it."
            case .paused where state.control.pauseIsUnknown && videoIsLost:
                "Recall is paused and screen video is off because your saved choices were lost."
            case .paused where state.control.pauseIsUnknown:
                "Recall is paused because your saved choice was lost."
            case .recording where videoIsLost, .paused where videoIsLost:
                picture + " Screen video is off because your saved choice was lost."
            default: picture
            }
        let callMode = state.control.callMode && !state.isAsleep
        self.init(
            glyph: glyph,
            showsCallMark: callMode,
            tooltip: callMode
                ? words + " " + (state.systemAudioWarning ?? "Call mode is on.") : words
        )
    }

    private static func picture(for state: MenuState) -> (Glyph, String) {
        switch state.phase {
        case .starting:
            (.starting, "Recall is starting.")
        case .recording:
            if let problem = state.permissionProblem {
                (.recording, problem + ".")
            } else if let issue = state.videoStorageIssue {
                (.recording, issue.explanation + " Check Settings → Storage.")
            } else if state.sourceFailure {
                (.recording, "Recall recording is limited.")
            } else {
                (.recording, "Recall is recording.")
            }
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
        }
    }
}
