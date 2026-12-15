import AppKit
import RecallKit

extension AppDelegate {
    func makeHome() -> HomeWindow {
        HomeWindow(
            today: TodayModel(
                moments: { [weak self] in self?.context?.database.moments },
                paused: { [weak self] in self?.controller.state.control.paused == true }
            ),
            claude: ClaudeModel(
                status: { [dataDirectory] in try ClaudeStatusFile.read(in: dataDirectory) },
                connect: { [weak self] in self?.showClaudeSetup() }
            ),
            openSearch: { [weak self] in self?.openSearchPage() }
        )
    }
}
