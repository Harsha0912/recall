import CoreGraphics

enum MenuBarItemPlace {
    static func isShown(
        windowVisible: Bool,
        occlusionVisible: Bool,
        frame: CGRect,
        screens: [CGRect]
    ) -> Bool {
        guard windowVisible, occlusionVisible, frame.width > 0, frame.height > 0 else {
            return false
        }
        return screens.contains { $0.intersects(frame) }
    }
}

struct MenuBarItemWatch: Equatable {
    static let settle: Double = 5

    private var hiddenSince: Double?
    private(set) var reported: Bool?

    mutating func saw(shown: Bool, at time: Double) -> Bool? {
        if shown {
            hiddenSince = nil
        } else if hiddenSince == nil {
            hiddenSince = time
        }
        let settled = shown || time - (hiddenSince ?? time) >= Self.settle
        guard settled, reported != shown else { return nil }
        reported = shown
        return shown
    }
}
