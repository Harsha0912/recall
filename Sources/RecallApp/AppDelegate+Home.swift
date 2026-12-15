import AppKit
import RecallServer

extension AppDelegate {
    func makeHome() -> HomeWindow {
        HomeWindow(
            today: TodayModel(
                moments: { [weak self] in self?.context?.database.moments },
                paused: { [weak self] in self?.controller.state.control.paused == true }
            ),
            reading: ReadingModel(queries: { [weak self] in self?.readingQueries() }),
            openSearch: { [weak self] in self?.openSearchPage() }
        )
    }

    private func readingQueries() -> RecallQueries? {
        guard let context else { return nil }
        return RecallQueries(
            database: context.database,
            searcher: ServiceSearch(database: context.database, engine: nil),
            control: controller.control,
            dataDirectory: context.dataDirectory
        )
    }
}
