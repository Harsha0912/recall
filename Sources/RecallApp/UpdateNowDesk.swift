import Foundation
import RecallKit

@MainActor
struct UpdateNowDesk {
    let box: UpdateNowBox
    let launch: UUID

    static func open(in dataDirectory: URL, launch: UUID, for updater: AppUpdater) -> UpdateNowDesk?
    {
        guard updater.isAvailable else { return nil }
        let desk = UpdateNowDesk(box: UpdateNowBox(dataDirectory: dataDirectory), launch: launch)
        desk.box.clear()
        return desk
    }

    @discardableResult
    func poll(updater: AppUpdater, clock: () -> Date = Date.init) -> UpdateNowBox.Taken {
        let taken = box.take(launch: launch, clock: clock)
        var dispatched = UpdateNowBox.Taken(expired: taken.expired)
        for request in taken.expired { updater.refuseLate(request) }
        for request in taken.fresh {
            if request.isFresh(at: clock()) {
                updater.handle(request)
                dispatched.fresh.append(request)
            } else {
                updater.refuseLate(request)
                dispatched.expired.append(request)
            }
        }
        return dispatched
    }
}
