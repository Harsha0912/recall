import Foundation
import Observation
import RecallKit

@MainActor
@Observable
final class ClaudeModel {
    private(set) var overview: ClaudeOverview?
    private(set) var hasRead = false
    private(set) var failed = false
    private(set) var day = Date()
    let connect: @MainActor () -> Void
    private let status: @Sendable () throws -> ClaudeStatus?
    @ObservationIgnored private var reading: Task<Void, Never>?

    init(
        status: @escaping @Sendable () throws -> ClaudeStatus?,
        connect: @escaping @MainActor () -> Void
    ) {
        self.status = status
        self.connect = connect
    }

    var notice: ClaudeOverview.Notice? {
        ClaudeOverview.notice(hasRead: hasRead, failed: failed, overview: overview)
    }

    func refresh(now: Date = Date()) {
        reading?.cancel()
        let status = self.status
        reading = Task {
            let read = Task.detached(priority: .userInitiated) {
                try status().map { ClaudeOverview(status: $0, now: now) }
            }
            do {
                let overview = try await read.value
                guard !Task.isCancelled else { return }
                self.overview = overview
                day = now
                hasRead = true
                failed = false
            } catch {
                guard !Task.isCancelled else { return }
                failed = true
            }
        }
    }
}
