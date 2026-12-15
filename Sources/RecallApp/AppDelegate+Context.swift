import AppKit
import RecallServer

extension AppDelegate {
    func copyContext() {
        let model = contextPreview.show()
        guard let context else {
            model.fail("History is not open.")
            return
        }
        let queries = RecallQueries(
            database: context.database,
            searcher: ServiceSearch(database: context.database, engine: nil),
            control: controller.control,
            dataDirectory: context.dataDirectory
        )
        Task {
            do {
                let note = try await Task.detached {
                    try queries.currentContext(QueryParameters([:]))
                }.value
                model.show(note)
            } catch {
                logger.error("copy context: \(String(describing: error), privacy: .public)")
                model.fail(error.localizedDescription)
            }
        }
    }
}
