import Foundation
import Observation
import RecallServer

@MainActor
@Observable
final class ReadingModel {
    private(set) var overview: ReadingOverview?
    private(set) var isOpen = false
    private(set) var failed = false
    private let queries: @MainActor () -> RecallQueries?
    @ObservationIgnored private var loading: Task<Void, Never>?

    init(queries: @escaping @MainActor () -> RecallQueries?) {
        self.queries = queries
    }

    var notice: ReadingOverview.Notice? {
        ReadingOverview.notice(isOpen: isOpen, failed: failed, overview: overview)
    }

    func refresh(now: Date = Date()) {
        loading?.cancel()
        guard let queries = queries() else {
            isOpen = false
            overview = nil
            return
        }
        isOpen = true
        let start = now.addingTimeInterval(-86_400 * Double(ReadingOverview.days))
        let limit = ReadingOverview.topicLimit
        loading = Task {
            let read = Task.detached(priority: .userInitiated) {
                ReadingOverview(
                    clusters: try queries.reading(from: start, to: now, limit: limit)
                )
            }
            do {
                let overview = try await read.value
                guard !Task.isCancelled else { return }
                self.overview = overview
                failed = false
            } catch {
                guard !Task.isCancelled else { return }
                failed = true
            }
        }
    }
}
