import Foundation
import RecallCore

@MainActor
struct UpdateNowDesk {
    private var inbox: UpdateNowInbox
    private let launch: UUID

    init(alreadyThere request: UpdateNowRequest?, launch: UUID) {
        inbox = UpdateNowInbox(alreadyThere: request)
        self.launch = launch
    }

    @discardableResult
    mutating func follow(
        _ state: RecordingState,
        now: Date,
        updater: AppUpdater
    ) -> UpdateNowRequest? {
        guard let request = inbox.take(state.updateNow, now: now, launch: launch) else {
            return nil
        }
        switch request.action {
        case .check:
            updater.checkReadiness(
                answering: request.requestedAt,
                historyBefore: request.historyBefore
            )
        case .install: updater.updateNow(from: .command, answering: request.requestedAt)
        case .cancel: updater.cancelUpdateNow(answering: request.requestedAt)
        }
        return request
    }
}
