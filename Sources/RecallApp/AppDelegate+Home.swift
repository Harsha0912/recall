import AppKit
import RecallKit
import RecallStorage

extension AppDelegate {
    func makeHome() -> HomeWindow {
        let today = TodayModel(moments: { [weak self] in self?.context?.database.moments })
        today.state = controller.state
        return HomeWindow(
            today: today,
            claude: ClaudeModel(read: { [weak self] in try await self?.currentContextNote() }),
            storage: StorageModel(read: { [weak self] in try await self?.storageOverview() }),
            act: { [weak self] action in self?.handle(action) }
        )
    }

    func storageOverview() async throws -> StorageOverview? {
        guard let context else { return nil }
        return try await Task.detached(priority: .utility) {
            let usage = try StorageUsage.measure(
                dataDirectory: context.dataDirectory,
                database: context.database
            )
            let free = DatabaseUpgrade.availableBytes(in: context.dataDirectory)
            let policy = context.retention
            return StorageOverview(
                usage: usage,
                budget: policy.budget(used: usage.sizes.total, free: free),
                free: free,
                policy: policy
            )
        }.value
    }
}
