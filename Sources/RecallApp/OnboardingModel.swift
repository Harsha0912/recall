import AppKit
import Observation
import RecallKit

@MainActor
@Observable
final class OnboardingModel {
    private(set) var steps: [OnboardingStep]
    private(set) var startsAtLogin: Bool
    private(set) var loginItemMessage: String?
    private(set) var menuBarIconHidden = false

    @ObservationIgnored private let permissions: [Permission]
    @ObservationIgnored private let check: () -> PermissionReport
    @ObservationIgnored private let ask: (Permission) async -> Void
    @ObservationIgnored private let openSettings: (URL) -> Void
    @ObservationIgnored private let guide: @MainActor (Permission) -> Void
    @ObservationIgnored private let endGuide: @MainActor () -> Void
    @ObservationIgnored private let loginItem: LoginItem
    @ObservationIgnored private var polling: Task<Void, Never>?
    @ObservationIgnored private let menuBarItemShown: () -> Bool?

    init(
        loginItem: LoginItem = .system,
        permissions: [Permission] = Permission.requestable,
        check: @escaping () -> PermissionReport = { Permissions.current() },
        ask: @escaping (Permission) async -> Void = { await Permissions.request($0) },
        openSettings: @escaping (URL) -> Void = { NSWorkspace.shared.open($0) },
        guide: @escaping @MainActor (Permission) -> Void = { PermissionGuide.shared.open($0) },
        endGuide: @escaping @MainActor () -> Void = { PermissionGuide.shared.close() },
        menuBarItemShown: @escaping () -> Bool? = { nil }
    ) {
        self.menuBarItemShown = menuBarItemShown
        self.menuBarIconHidden = menuBarItemShown() == false
        self.permissions = permissions
        self.check = check
        self.ask = ask
        self.openSettings = openSettings
        self.guide = guide
        self.endGuide = endGuide
        self.loginItem = loginItem
        self.steps = OnboardingStep.steps(for: check(), permissions: permissions)
        self.startsAtLogin = loginItem.isOn
    }

    var isReturning = false

    var returnSummary: String? {
        guard isReturning else { return nil }
        let done = steps.filter(\.isDone).map(\.title)
        guard !done.isEmpty else { return nil }
        let on = "\(done.formatted(.list(type: .and))) \(done.count == 1 ? "is" : "are") on."
        let left = missing.map(\.title)
        return left.isEmpty
            ? "\(on) Nothing is left to allow."
            : "\(on) Left to allow, if you want: \(left.formatted(.list(type: .and)))."
    }

    var missing: [Permission] {
        steps.filter { !$0.isDone }.map(\.permission)
    }

    func refresh() {
        steps = OnboardingStep.steps(for: check(), permissions: permissions)
        let hidden = menuBarItemShown() == false
        if hidden != menuBarIconHidden {
            menuBarIconHidden = hidden
        }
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
        endGuide()
        polling?.cancel()
        polling = nil
    }

    func allow(_ permission: Permission) async {
        guard permissions.contains(permission) else { return }
        guard !PermissionGuide.guided.contains(permission) else { return guide(permission) }
        endGuide()
        let before = check().state(of: permission)
        await ask(permission)
        refresh()
        let after = check().state(of: permission)
        if before == .denied, after != .granted, let url = permission.settingsURL {
            openSettings(url)
        }
    }

    func setStartsAtLogin(_ enabled: Bool) {
        do {
            let status = try loginItem.setEnabled(enabled)
            if status == .requiresApproval { endGuide() }
            loginItemMessage = status == .requiresApproval ? LoginItem.describe(status) : nil
        } catch {
            loginItemMessage =
                "Recall couldn’t change this setting. \(error.localizedDescription)"
        }
        startsAtLogin = loginItem.isOn
    }
}
