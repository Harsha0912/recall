import Foundation
import Observation
import RecallKit

@MainActor
@Observable
final class VisualAccessModel {
    private let pairings: VisualPairings
    private let registrations: VisualRegistrations
    private let recall: URL
    private let endSession: (UUID) -> Void
    private(set) var sessions: [VisualSession] = []
    private(set) var registered: [VisualClientKind: VisualRegistration] = [:]
    private(set) var setup: (kind: VisualClientKind, text: String)?
    private(set) var message: String?
    var code = ""

    init(
        pairings: VisualPairings,
        registrations: VisualRegistrations,
        recall: URL,
        endSession: @escaping (UUID) -> Void = { _ in }
    ) {
        self.pairings = pairings
        self.registrations = registrations
        self.recall = recall
        self.endSession = endSession
    }

    var canPair: Bool {
        VisualPairings.normalized(code).count == VisualPairings.length
            && sessions.contains { $0.pendingCode != nil }
    }

    func refresh() {
        sessions = pairings.sessions
        var found: [VisualClientKind: VisualRegistration] = [:]
        for kind in VisualClientKind.allCases {
            found[kind] = try? registrations.registration(for: kind)
        }
        registered = found
    }

    func pair() {
        guard canPair else { return }
        switch pairings.pair(code: code) {
        case .paired(let session):
            message = "Paired this \(session.kind.displayName) session only."
            code = ""
        case .noMatch:
            message = "No waiting session has that code. Check the code in the chat."
        }
        refresh()
    }

    func end(_ session: VisualSession) {
        pairings.end(session: session.id)
        endSession(session.id)
        message = "Ended. That session must pair again to ask for screen images."
        refresh()
    }

    func register(_ kind: VisualClientKind) {
        do {
            let registration = try registrations.register(kind, now: Date())
            let launch = VisualLaunch(
                recall: recall,
                dataDirectory: registrations.dataDirectory,
                registration: registration
            )
            setup = (kind, kind == .t3 ? launch.t3Entry : launch.claudeCommand)
            message = nil
        } catch {
            message = "Recall couldn’t save the \(kind.displayName) setup."
        }
        refresh()
    }

    func remove(_ kind: VisualClientKind) {
        let ending = pairings.sessions.filter { $0.kind == kind }.map(\.id)
        pairings.end(kind: kind)
        ending.forEach(endSession)
        if setup?.kind == kind { setup = nil }
        do {
            try registrations.revoke(kind)
            message =
                "Removed \(kind.displayName). Recall refuses its screen image sessions. "
                + "Also remove \(VisualLaunch.serverName) from its MCP settings."
        } catch {
            message = "Recall couldn’t remove the \(kind.displayName) setup."
        }
        refresh()
    }

    func closeSetup() {
        setup = nil
    }
}

extension VisualSession {
    var hostLabel: String {
        "Started by \(host.identifier), signed by team \(host.team)."
    }

    var stateLabel: String {
        switch state {
        case .pending(_, let until):
            "Waiting for the code shown in its chat until \(until.formatted(date: .omitted, time: .shortened))."
        case .paired(let at):
            "Paired at \(at.formatted(date: .omitted, time: .shortened)). It can ask for screen images. You approve each one."
        }
    }
}
