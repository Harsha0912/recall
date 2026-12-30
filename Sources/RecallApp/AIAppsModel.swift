import Observation
import RecallKit

protocol AIAppManaging: Actor {
    func detect(_ app: AIApp) async -> AIAppState
    func check(_ app: AIApp) async throws -> AIAppState
    func connect(_ app: AIApp) async throws -> AIAppState
    func disconnect(_ app: AIApp) async throws -> AIAppState
}

extension AIAppSetup: AIAppManaging {}

enum AIAppChange: Equatable {
    case connect(AIApp)
    case disconnect(AIApp)

    var title: String {
        switch self {
        case .connect: "Connect"
        case .disconnect: "Disconnect"
        }
    }

    var app: AIApp {
        switch self {
        case .connect(let app), .disconnect(let app): app
        }
    }
}

@MainActor
@Observable
final class AIAppsModel {
    private let setup: any AIAppManaging
    private(set) var states: [AIApp: AIAppState] = [:]
    private(set) var failures: [AIApp: String] = [:]
    private(set) var removed: Set<AIApp> = []
    private(set) var pending: AIAppChange?
    private(set) var busy = false
    private(set) var slowChecks: Set<AIApp> = []
    private var unseen: Set<AIApp> = []
    private var cancelled = false
    private var closed = false
    private var running: AIAppChange?
    private var work: Task<AIAppState, any Error>?

    var canCancel: Bool { work != nil }

    init(setup: any AIAppManaging) {
        self.setup = setup
    }

    func detect() async {
        closed = false
        guard !busy, pending == nil else { return }
        busy = true
        for app in AIApp.allCases where !unseen.contains(app) {
            states[app] = await setup.detect(app)
            failures[app] = nil
        }
        slowChecks = []
        busy = false
    }

    func check(_ app: AIApp) async {
        guard !busy, pending == nil else { return }
        busy = true
        cancelled = false
        do {
            let state = try await run { try await $0.check(app) }
            slowChecks.remove(app)
            states[app] = state
            if state != .unavailable {
                failures[app] = nil
                unseen.remove(app)
            }
            if state != .available { removed.remove(app) }
        } catch AISetupError.slow {
            states[app] = .unavailable
            removed.remove(app)
            slowChecks.insert(app)
        } catch {}
        busy = false
    }

    func change(for app: AIApp) -> AIAppChange? {
        switch states[app] {
        case .available: .connect(app)
        case .registered, .connected: .disconnect(app)
        default: nil
        }
    }

    func request(_ app: AIApp) {
        guard !busy, pending == nil else { return }
        pending = change(for: app)
    }

    func cancel() {
        pending = nil
        guard busy else { return }
        cancelled = true
        work?.cancel()
    }

    func windowClosed() {
        closed = true
        if case .disconnect = running {
            pending = nil
        } else {
            cancel()
        }
    }

    private func run(
        _ action: @escaping @Sendable (any AIAppManaging) async throws -> AIAppState
    ) async throws -> AIAppState {
        let task = Task { [setup] in try await action(setup) }
        if cancelled { task.cancel() }
        work = task
        defer { work = nil }
        return try await task.value
    }

    func confirm() async {
        guard let change = takeConfirmed() else { return }
        await carryOut(change)
    }

    func takeConfirmed() -> AIAppChange? {
        guard let change = pending else { return nil }
        pending = nil
        busy = true
        cancelled = false
        running = change
        return change
    }

    func carryOut(_ change: AIAppChange) async {
        let app = change.app
        var isGone = false
        failures[app] = nil
        slowChecks.remove(app)
        unseen.remove(app)
        do {
            switch change {
            case .connect:
                states[app] = try await run { try await $0.connect(app) }
                removed.remove(app)
            case .disconnect:
                states[app] = try await run { try await $0.disconnect(app) }
                isGone = states[app] == .available
                if isGone { removed.insert(app) }
            }
        } catch is CancellationError {
            let access = change == .connect(app) ? app.stopAccess : app.mayHaveAccess
            failures[app] = "\(change.title) was stopped. \(access)"
        } catch {
            states[app] = .unavailable
            let reason = (error as? AISetupError)?.errorDescription ?? "Check the app’s settings."
            failures[app] = "\(change.title) failed. \(reason)"
            switch (change, error as? AISetupError) {
            case (.connect, .undone): failures[app]? += " \(app.stopAccess)"
            case (.connect, .changed): failures[app]? += " \(app.mayHaveAccess)"
            case (.disconnect, _): failures[app]? += " \(app.mayHaveAccess)"
            default: break
            }
        }
        if cancelled || closed, !isGone { unseen.insert(app) }
        running = nil
        busy = false
    }
}
