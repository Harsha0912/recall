import Observation
import RecallKit

protocol AIAppManaging: Actor {
    func detect(_ app: AIApp) async -> AIAppState
    func status(_ app: AIApp) async -> AIAppState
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

    init(setup: any AIAppManaging) {
        self.setup = setup
    }

    func detect() async {
        guard !busy, pending == nil else { return }
        busy = true
        for app in AIApp.allCases {
            states[app] = await setup.detect(app)
            failures[app] = nil
        }
        busy = false
    }

    func check(_ app: AIApp) async {
        guard !busy, pending == nil else { return }
        busy = true
        states[app] = await setup.status(app)
        if states[app] != .unavailable { failures[app] = nil }
        if states[app] != .available { removed.remove(app) }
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
    }

    func confirm() async {
        guard let change = pending else { return }
        pending = nil
        busy = true
        let app = change.app
        failures[app] = nil
        do {
            switch change {
            case .connect:
                states[app] = try await setup.connect(app)
                removed.remove(app)
            case .disconnect:
                states[app] = try await setup.disconnect(app)
                if states[app] == .available { removed.insert(app) }
            }
        } catch {
            states[app] = .unavailable
            let reason = (error as? AISetupError)?.errorDescription ?? "Check the app’s settings."
            failures[app] = "\(change.title) failed. \(reason)"
        }
        busy = false
    }
}
