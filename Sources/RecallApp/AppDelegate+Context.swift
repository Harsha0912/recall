import AppKit
import RecallServer

extension AppDelegate {
    func currentContextNote() async throws -> String? {
        guard let context else { return nil }
        let queries = RecallQueries(
            database: context.database,
            searcher: ServiceSearch(database: context.database, engine: nil),
            control: controller.control,
            dataDirectory: context.dataDirectory
        )
        return try await Task.detached {
            try queries.currentContext(QueryParameters([:]))
        }.value
    }

    func copyContext() {
        Task {
            do {
                guard let note = try await currentContextNote() else { return }
                NSPasteboard.general.clearContents()
                NSPasteboard.general.setString(note, forType: .string)
                statusItem.flash()
            } catch {
                logger.error("copy context: \(String(describing: error), privacy: .public)")
            }
        }
    }
}
