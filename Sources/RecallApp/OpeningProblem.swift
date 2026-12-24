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

    enum NextStep: String {
        case openAgain = "open this again"
        case openTimelineAgain = "open the timeline again"
        case tryAgain = "try again"
    }

    static func unreachedAudio(_ next: NextStep) -> String {
        unreached("audio", next) + " Your transcript is still here."
    }

    static func unreachedVideo(_ next: NextStep) -> String { unreached("video", next) }

    private static func unreached(_ recording: String, _ next: NextStep) -> String {
        "This \(recording) isn’t on this Mac, and Recall couldn’t reach Google Drive. Check your "
            + "internet connection, then \(next.rawValue)."
    }

    static func audio(after error: any Error) -> String {
        DriveProblem.isOffline(error) ? unreachedAudio(.openAgain) : audio
    }

    func message(after error: any Error, next: NextStep = .openAgain) -> String {
        if Self.isGone(error) { return "This \(rawValue) is no longer available." }
        if self == .frame, DriveProblem.isOffline(error) { return Self.unreachedVideo(next) }
        return "Recall couldn’t load this \(rawValue)."
    }
}
