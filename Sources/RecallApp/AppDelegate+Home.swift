import AppKit

extension AppDelegate {
    func makeHome() -> HomeWindow {
        HomeWindow(
            today: TodayModel(
                moments: { [weak self] in self?.context?.database.moments },
                paused: { [weak self] in self?.controller.state.control.paused == true }
            ),
            openSearch: { [weak self] in self?.openSearchPage() }
        )
    }
}
