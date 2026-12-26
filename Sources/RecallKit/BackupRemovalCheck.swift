import Foundation
import RecallStorage

@MainActor
package final class BackupRemovalCheck {
    package static let interval: TimeInterval = 30

    private var due = Date.distantPast
    private var isReading = false
    private var changes = 0

    package init() {}

    package func historyChanged() {
        changes += 1
        due = .distantPast
    }

    package func readIfDue(
        from database: RecallDatabase,
        now: Date = Date(),
        then report: @escaping @MainActor (_ isPending: Bool) -> Void
    ) {
        guard !isReading, due <= now else { return }
        due = now.addingTimeInterval(Self.interval)
        isReading = true
        let changesBefore = changes
        Task {
            let answer = try? await OwnThread.run { _ in try database.hasPendingBackupRemoval() }
            isReading = false
            guard changes == changesBefore else { return }
            report(answer != false)
        }
    }
}
