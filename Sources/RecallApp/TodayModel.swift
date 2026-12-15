import Foundation
import Observation
import RecallStorage

@MainActor
@Observable
final class TodayModel {
    private(set) var overview: TodayOverview?
    private(set) var day = Date()
    private(set) var isOpen = false
    private(set) var isPaused = false
    private(set) var failed = false
    private let moments: @MainActor () -> MomentStore?
    private let paused: @MainActor () -> Bool
    @ObservationIgnored private var reading: Task<Void, Never>?

    init(
        moments: @escaping @MainActor () -> MomentStore?,
        paused: @escaping @MainActor () -> Bool
    ) {
        self.moments = moments
        self.paused = paused
    }

    var notice: TodayOverview.Notice? {
        TodayOverview.notice(isOpen: isOpen, failed: failed, isPaused: isPaused, overview: overview)
    }

    func refresh(now: Date = Date()) {
        isPaused = paused()
        reading?.cancel()
        guard let store = moments() else {
            isOpen = false
            overview = nil
            return
        }
        isOpen = true
        let start = Calendar.current.startOfDay(for: now)
        reading = Task {
            let read = Task.detached(priority: .userInitiated) {
                TodayOverview(
                    moments: try store.moments(from: start, to: now, withText: false),
                    away: try store.awayStretches(from: start, to: now)
                )
            }
            do {
                let overview = try await read.value
                guard !Task.isCancelled else { return }
                self.overview = overview
                day = now
                failed = false
            } catch {
                guard !Task.isCancelled else { return }
                failed = true
            }
        }
    }
}
