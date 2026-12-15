import Foundation
import Observation
import RecallStorage

@MainActor
@Observable
final class TodayModel {
    private(set) var overview: TodayOverview?
    private(set) var day = Date()
    private(set) var isOpen = false
    var state = MenuState()
    private(set) var failed = false
    private let moments: @MainActor () -> MomentStore?
    @ObservationIgnored private var reading: Task<Void, Never>?

    init(moments: @escaping @MainActor () -> MomentStore?) {
        self.moments = moments
    }

    var notice: TodayOverview.Notice? {
        TodayOverview.notice(
            isOpen: isOpen,
            failed: failed,
            isPaused: state.control.paused,
            overview: overview
        )
    }

    func refresh(now: Date = Date()) {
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
