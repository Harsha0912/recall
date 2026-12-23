import Foundation

enum OpeningProblem: String {
    case moment
    case frame

    static func isGone(_ error: any Error) -> Bool {
        (error as? CocoaError)?.code == .fileNoSuchFile
    }

    static let timeline = "Recall couldn’t load this timeline. Open it again."
    static let noTimeline = "Recall can’t show this timeline right now."
    static let speechScreen = "Recall couldn’t load the screen for this speech."
    static let localScreen = "Recall couldn’t load this screen."
    static let audio = "This audio can’t be played. Your transcript is still here."

    func message(after error: any Error) -> String {
        if Self.isGone(error) { return "This \(rawValue) is no longer available." }
        return "Recall couldn’t load this \(rawValue)."
    }
}
