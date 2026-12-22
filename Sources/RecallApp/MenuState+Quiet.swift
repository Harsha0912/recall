import RecallKit

extension MenuState {
    var shownQuietStop: QuietStop? {
        phase == .recording || phase == .starting ? quietStop : nil
    }

    var isHistoryBusy: Bool { deletionsRunning > 0 || isCleaningUp }

    var expectedWork: QuietWatch.Expected {
        let text =
            isDatabaseOpen && (phase == .recording || phase == .starting)
            && control.recordsScreen
        return QuietWatch.Expected(text: text, pictures: text && saysItRecordsPictures)
    }

    private var saysItRecordsPictures: Bool {
        control.recordsScreenPixels
            && sourceLines.contains {
                $0.hasPrefix("Visual record: recording")
                    || $0.hasPrefix("Visual record: no frames from macOS")
            }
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
