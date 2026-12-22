import RecallKit

extension MenuState {
    var shownQuietStop: QuietStop? { phase == .recording ? quietStop : nil }

    var expectedWork: QuietWatch.Expected {
        let text = isDatabaseOpen && phase == .recording && control.recordsScreen
        return QuietWatch.Expected(
            text: text,
            pictures: text && control.recordsScreenPixels && permissionProblem == nil
        )
    }
}

extension QuietStop {
    var menuTitle: String {
        switch part {
        case .looking: "Not Reading the Screen"
        case .answering, .pictures: "Recording Limited"
        }
    }
}
