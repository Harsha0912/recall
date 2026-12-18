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

    func showSetup(_ kind: VisualClientKind) {
        do {
            setup = (kind, try setupText(kind))
            message = nil
        } catch {
            message = "Recall couldn’t save the \(kind.displayName) setup."
        }
        refresh()
    }

    private func setupText(_ kind: VisualClientKind) throws -> String {
        switch kind {
        case .codex:
            return VisualLaunch.codexConnectCommand(
                recall: recall,
                dataDirectory: registrations.dataDirectory
            )
        case .t3:
            return try launch(kind).t3Entry
        case .claudeCode:
            return try launch(kind).claudeCommand
        }
    }

    private func launch(_ kind: VisualClientKind) throws -> VisualLaunch {
        VisualLaunch(
            recall: recall,
            dataDirectory: registrations.dataDirectory,
            registration: try registrations.register(kind, now: Date())
        )
    }

    func remove(_ kind: VisualClientKind) {
        if setup?.kind == kind { setup = nil }
        do {
            try registrations.revoke(kind)
            message = Self.removedNote(kind)
        } catch {
            message = "Recall couldn’t remove the \(kind.displayName) setup."
        }
        let ending = pairings.sessions.filter { $0.kind == kind }.map(\.id)
        pairings.end(kind: kind)
        ending.forEach(endSession)
        refresh()
    }

    func closeSetup() {
        setup = nil
        refresh()
    }

    static func setupHeading(_ kind: VisualClientKind) -> String {
        switch kind {
        case .t3:
            "Add this MCP server in T3 Code, scoped to one project:"
        case .claudeCode:
            "Run this once in Terminal:"
        case .codex:
            "Run this once in Terminal. It checks Codex’s MCP settings, then adds "
                + "\(VisualLaunch.serverName) for your Codex user across projects. "
                + VisualLaunch.codexTextAccess
                + " A Codex session must still pair, and you approve every image."
        }
    }

    static func removedNote(_ kind: VisualClientKind) -> String {
        let removed = "Removed \(kind.displayName). Recall refuses its screen image sessions. "
        switch kind {
        case .t3, .claudeCode:
            return removed + "Also remove \(VisualLaunch.serverName) from its MCP settings."
        case .codex:
            return removed + "If the \(VisualLaunch.serverName) entry belongs to this setup, "
                + "also run codex mcp remove \(VisualLaunch.serverName)."
        }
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
