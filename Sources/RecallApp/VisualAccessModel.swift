import Foundation
import Observation
import RecallKit
import RecallServer

struct VisualSession: Equatable, Identifiable {
    let id: UUID
    let kind: VisualClientKind
    let registration: UUID
    let launcher: VisualCodeIdentity

    init?(_ connection: VisualRecipient) {
        guard let kind = VisualClientKind(rawValue: connection.client.kind) else { return nil }
        self.kind = kind
        id = connection.session
        registration = connection.registration
        launcher = connection.client.launcher
    }

    var hostLabel: String? {
        ShareRecipient.signed("\(launcher.identifier) (\(launcher.team))")
    }
}

@MainActor
@Observable
final class VisualAccessModel {
    private let connections: () -> [VisualRecipient]
    private let lookupIssues: () -> [UUID: VisualLookupIssue]
    private let permissionChanged: (UUID) -> Void
    private let registrations: VisualRegistrations
    private let recall: URL
    private let endSession: (UUID) -> Void
    private(set) var sessions: [VisualSession] = []
    private(set) var imageHints: [UUID: String] = [:]
    private(set) var registered: [VisualClientKind: VisualRegistration] = [:]
    private(set) var setup: (kind: VisualClientKind, text: String)?
    private(set) var message: String?

    init(
        connections: @escaping () -> [VisualRecipient],
        registrations: VisualRegistrations,
        recall: URL,
        permissionChanged: @escaping (UUID) -> Void,
        endSession: @escaping (UUID) -> Void,
        lookupIssues: @escaping () -> [UUID: VisualLookupIssue] = { [:] }
    ) {
        self.connections = connections
        self.lookupIssues = lookupIssues
        self.permissionChanged = permissionChanged
        self.registrations = registrations
        self.recall = recall
        self.endSession = endSession
    }

    func refresh() {
        var found: [VisualClientKind: VisualRegistration] = [:]
        for kind in VisualClientKind.allCases {
            found[kind] = try? registrations.registration(for: kind)
        }
        registered = found
        sessions = connections().compactMap(VisualSession.init)
            .filter { found[$0.kind]?.id == $0.registration }
            .sorted { $0.id.uuidString < $1.id.uuidString }
        let active = Set(sessions.map(\.id))
        imageHints = lookupIssues().filter { active.contains($0.key) }.mapValues(Self.hint)
    }

    nonisolated private static func hint(_ issue: VisualLookupIssue) -> String {
        switch issue {
        case .noMatch:
            "No matching image was available. If you just finished marking, wait a few seconds and try the same interval."
        case .unverified:
            "Recall couldn’t verify these frames for sharing. Check Hidden Apps. For new recordings, turn on Save Screen Video and Steady Video Sampling."
        case .foreground:
            "Recall couldn’t confirm which app was in front. Try an interval when you stayed in one app."
        case .otherDisplay:
            "Another display was recorded within an hour of this time. Recall can’t verify the active display."
        case .withheld:
            "No image passed all the recording and privacy checks. Try a different time."
        }
    }

    func allowFullAccess(_ session: VisualSession) {
        guard let expected = registered[session.kind],
            expected.id == session.registration, expected.fullAccess == nil,
            session.hostLabel != nil, connections().compactMap(VisualSession.init).contains(session)
        else {
            message = "This connection changed. Check the app and try again."
            refresh()
            return
        }
        let grant = VisualImageGrant(
            team: session.launcher.team,
            identifier: session.launcher.identifier
        )
        save(grant, for: expected)
    }

    func stopFullAccess(_ registration: VisualRegistration) {
        guard registration.fullAccess != nil else { return }
        save(nil, for: registration)
    }

    private func save(_ grant: VisualImageGrant?, for registration: VisualRegistration) {
        do {
            try registrations.setFullAccess(grant, for: registration)
            permissionChanged(registration.id)
            message =
                grant == nil
                ? "Full image access is off. Future requests need a review."
                : "\(registration.kind.displayName) can now get screen images without asking each time."
        } catch {
            message =
                "Recall couldn’t change image access. Check the current setting and try again."
        }
        refresh()
    }

    func end(_ session: VisualSession) {
        endSession(session.id)
        message = "Session ended. To block future connections, remove the app."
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
        let ending = connections().filter { $0.client.kind == kind.rawValue }.map(\.session)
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
                + " You can allow full image access when the first session connects."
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
