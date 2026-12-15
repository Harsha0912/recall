import AppKit
import RecallServer
import RecallStorage

extension AppDelegate {
    func copyContext() {
        guard let context else { return }
        let database = context.database.hiding(context.config.claudeHidden)
        let queries = RecallQueries(
            database: database,
            searcher: ServiceSearch(database: database, engine: nil),
            control: controller.control,
            dataDirectory: context.dataDirectory
        )
        Task {
            do {
                let note = try await Task.detached { [contextSharing] in
                    try queries.refreshingClaudeFilter(using: contextSharing).currentContext(
                        QueryParameters([:])
                    )
                }.value
                NSPasteboard.general.clearContents()
                NSPasteboard.general.setString(note, forType: .string)
                statusItem.flash()
            } catch {
                logger.error("copy context: \(String(describing: error), privacy: .public)")
            }
        }
    }
}
