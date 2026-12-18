import AppKit
import RecallKit

extension AppDelegate {
    func askSessionsToClose() {
        do {
            let stop = try RecallSessions.requestStop(
                .quit,
                hold: SessionStop.quitHold,
                in: dataDirectory
            )
            let open = RecallSessions.live(in: dataDirectory).count
            let reason = stop.reason.rawValue
            logger.log(
                "asked \(open) assistant connections to close for \(reason, privacy: .public)"
            )
        } catch {
            let reason = String(describing: error)
            logger.error(
                "could not ask assistant connections to close: \(reason, privacy: .public)"
            )
        }
    }

    func allowSessionsAfterQuit() {
        RecallSessions.clearStop(in: dataDirectory) { $0.reason == .quit }
    }
}
