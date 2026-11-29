import AppKit
import Observation
import RecallKit

/// Keeps the onboarding steps up to date while the window is open.
///
/// macOS sends no event when a permission switch flips, so the model checks
/// once a second. Checking never shows a dialog. The three closures are the
/// real system calls by default; tests pass fakes.
@MainActor
@Observable
final class OnboardingModel {
    private(set) var steps: [OnboardingStep]
    private(set) var startsAtLogin: Bool
    /// Shown under the toggle when macOS needs approval or says no.
    private(set) var loginItemMessage: String?

    @ObservationIgnored private let check: () -> PermissionReport
    @ObservationIgnored private let ask: (Permission) async -> Void
    @ObservationIgnored private let openSettings: (URL) -> Void
    @ObservationIgnored private let loginItem: LoginItem
    @ObservationIgnored private var polling: Task<Void, Never>?

    init(
        loginItem: LoginItem = .system,
        check: @escaping () -> PermissionReport = { Permissions.current() },
        ask: @escaping (Permission) async -> Void = { await Permissions.request($0) },
        openSettings: @escaping (URL) -> Void = { NSWorkspace.shared.open($0) }
    ) {
        self.check = check
        self.ask = ask
        self.openSettings = openSettings
        self.loginItem = loginItem
        self.steps = OnboardingStep.steps(for: check())
        self.startsAtLogin = loginItem.isOn
    }

    /// The permissions still missing. Finishing or skipping remembers them,
    /// so the window does not come back for them.
    var missing: [Permission] {
        steps.filter { !$0.isDone }.map(\.permission)
    }

    func refresh() {
        steps = OnboardingStep.steps(for: check())
    }

    func startPolling() {
        polling?.cancel()
        polling = Task { [weak self] in
            while !Task.isCancelled {
                try? await Task.sleep(for: .seconds(1))
                self?.refresh()
            }
        }
    }

    func stopPolling() {
        polling?.cancel()
        polling = nil
    }

    /// The step's button. Asks macOS first, which shows its dialog the
    /// first time and does nothing after. If the permission still reads as
    /// denied, opens its page in System Settings, where the switch is.
    func allow(_ permission: Permission) async {
        let before = check().state(of: permission)
        await ask(permission)
        refresh()
        let after = check().state(of: permission)
        if before == .denied, after != .granted, let url = permission.settingsURL {
            openSettings(url)
        }
    }

    /// The "Start Recall when I log in" toggle.
    func setStartsAtLogin(_ enabled: Bool) {
        do {
            let status = try loginItem.setEnabled(enabled)
            loginItemMessage = status == .requiresApproval ? LoginItem.describe(status) : nil
        } catch {
            loginItemMessage = "macOS said no: \(error.localizedDescription)"
        }
        startsAtLogin = loginItem.isOn
    }
}
