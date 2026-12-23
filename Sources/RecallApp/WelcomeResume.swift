import RecallKit

@MainActor
final class WelcomeResume {
    var choice = RestoreChoice()
    var start: () -> Void = {}
    private(set) var queued: Task<Void, Never>?

    func stateChanged(_ state: MenuState) {
        guard choice.resumes(isPaused: state.control.paused) else { return }
        queued = Task { if choice.isWaiting, !choice.isRestoring { start() } }
    }

    func holdsBack(_ change: ControlAction) -> Bool {
        guard case .resume = change else { return false }
        return choice.isRestoring && false
    }
}
