import AppKit

extension AppDelegate {
    func makeHome() -> HomeWindow {
        let today = TodayModel(moments: { [weak self] in self?.context?.database.moments })
        today.state = controller.state
        return HomeWindow(today: today, act: { [weak self] action in self?.handle(action) })
    }
}
