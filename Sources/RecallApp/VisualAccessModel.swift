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

enum VisualSessionState: Equatable {
    case incompatible, unproven, review, ready, denied
}

struct VisualStatus: Equatable {
    let title: String
    let next: String?
}

@MainActor
@Observable
final class VisualAccessModel {
    private let connections: () -> [VisualRecipient]
    private let lookupIssues: () -> [UUID: VisualLookupIssue]
    private let outcomeSource: () -> [UUID: VisualOutcome]
    private let checkSource: () -> [UUID: VisualCheckResult]
    private let permissionChanged: (UUID) -> Void
    private let registrations: VisualRegistrations
    private let recall: URL
    private let endSession: (UUID) -> Void
    private(set) var sessions: [VisualSession] = []
    private(set) var outdated: [VisualSession] = []
    private(set) var imageHints: [UUID: String] = [:]
    private(set) var outcomes: [UUID: VisualOutcome] = [:]
    private(set) var checks: [UUID: VisualCheckResult] = [:]
    private(set) var registered: [VisualClientKind: VisualRegistration] = [:]
    private(set) var setup: (kind: VisualClientKind, text: String)?
    private(set) var notice: (kind: VisualClientKind, text: String)?

    init(
        connections: @escaping () -> [VisualRecipient],
        registrations: VisualRegistrations,
        recall: URL,
        permissionChanged: @escaping (UUID) -> Void,
        endSession: @escaping (UUID) -> Void,
        lookupIssues: @escaping () -> [UUID: VisualLookupIssue] = { [:] },
        outcomes: @escaping () -> [UUID: VisualOutcome] = { [:] },
        checks: @escaping () -> [UUID: VisualCheckResult] = { [:] }
    ) {
        self.connections = connections
        self.lookupIssues = lookupIssues
        self.outcomeSource = outcomes
        self.checkSource = checks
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
        let live = connections().compactMap(VisualSession.init)
            .sorted { $0.id.uuidString < $1.id.uuidString }
        sessions = live.filter { found[$0.kind]?.id == $0.registration }
        outdated = live.filter { found[$0.kind]?.id != $0.registration }
        let active = Set(sessions.map(\.id))
        imageHints = lookupIssues().filter { active.contains($0.key) }.mapValues(Self.hint)
        outcomes = outcomeSource().filter { active.contains($0.key) }
        checks = checkSource().filter { active.contains($0.key) }
    }

    func sessions(for kind: VisualClientKind) -> [VisualSession] {
        (sessions + outdated).filter { $0.kind == kind }
    }

    func state(of session: VisualSession) -> VisualSessionState {
        guard sessions.contains(session) else { return .incompatible }
        guard session.hostLabel != nil else { return .unproven }
        guard let grant = registered[session.kind]?.fullAccess else { return .review }
        return Self.matches(grant, session.launcher) ? .ready : .denied
    }

    func status(_ kind: VisualClientKind) -> VisualStatus {
        guard let entry = registered[kind] else {
            return VisualStatus(
                title: "Off. \(kind.displayName) can’t get screen images.",
                next: "To turn images on, choose Set Up."
            )
        }
        let live = sessions.filter { $0.kind == kind }
        let grant = entry.fullAccess
        let launcher = grant.flatMap(Self.label)
        guard !live.isEmpty else {
            let start =
                kind == .t3
                ? "Open the T3 Code project that has this server and start a new thread."
                : "Start a new \(kind.displayName) session."
            return VisualStatus(
                title: grant == nil
                    ? "Set up. Waiting for a \(kind.displayName) session to connect."
                    : "Full access is on for \(launcher ?? "a saved launcher"). No session is connected.",
                next: start
            )
        }
        let states = live.map(state(of:))
        if states.contains(.ready) {
            let read = live.contains { session in
                guard state(of: session) == .ready, case .confirmed = checks[session.id] else {
                    return false
                }
                return true
            }
            return VisualStatus(
                title: "Ready. Image requests from \(launcher ?? "this app") get images without asking. Nothing was sent to check this.",
                next: read
                    ? nil
                    : "To confirm \(kind.displayName) can read images, ask it to run \(Self.checkTool)."
            )
        }
        if states.contains(.denied) {
            return VisualStatus(
                title: "Access denied. Full access belongs to \(launcher ?? "a different launcher"), not to the connected session.",
                next: "Start the session from \(launcher ?? "that launcher"), or choose Review Each Image."
            )
        }
        if states.contains(.review) {
            return VisualStatus(
                title: "Connected. Each image waits for your approval in Recall.",
                next: "To skip the review, choose Allow Full Access on the session."
            )
        }
        return VisualStatus(
            title: "Connected, but Recall can’t prove which app started the session.",
            next: "End the session and start it again from \(kind.displayName)."
        )
    }

    nonisolated static func sessionNote(_ state: VisualSessionState) -> String {
        switch state {
        case .incompatible:
            "Uses an older setup. It can’t get images. End it and start a new session."
        case .unproven:
            "Unproven origin. Recall can’t show the signed launcher, so this session can’t get images."
        case .review:
            "Waiting for approval. Each image needs your review."
        case .ready:
            "Full access. Images are sent without asking."
        case .denied:
            "Access denied. This launcher doesn’t have full access."
        }
    }

    nonisolated static func outcomeNote(_ status: VisualAttemptStatus) -> String? {
        switch status {
        case .delivered:
            "Last image sent. The app hasn’t confirmed it could open it."
        case .interrupted, .unconfirmed:
            "Last image may be only partly sent. Recall can’t confirm it arrived."
        case .failed:
            "Last image wasn’t sent."
        case .declined:
            "You declined the last request."
        case .expired:
            "The last request ran out of time. Nothing was sent."
        case .revoked:
            "The last request was stopped by an access change. Nothing was sent."
        case .cancelled:
            "The app replaced its last request with a new one."
        case .awaiting, .approved, .delivering, .sending, .disconnected:
            nil
        }
    }

    nonisolated static let checkTool = "check_screen_image_access"

    nonisolated static func checkNote(_ result: VisualCheckResult) -> String {
        switch result {
        case .issued:
            "Test card issued. Not confirmed yet."
        case .confirmed:
            "Test card confirmed. The app read a generated card. Real images still depend on what was recorded."
        case .mismatched:
            "Test card not confirmed. The app’s answer didn’t match. It can ask for a new card."
        case .expired:
            "Test card not confirmed. The app didn’t answer in time. If it can’t view images, it can’t use screen images."
        }
    }

    nonisolated static func checkTime(_ result: VisualCheckResult) -> Date {
        switch result {
        case .issued(let at), .confirmed(let at), .mismatched(let at), .expired(let at): at
        }
    }

    nonisolated private static func hint(_ issue: VisualLookupIssue) -> String {
        switch issue {
        case .noMatch:
            "No eligible image. If you just finished marking, wait a few seconds and try the same interval."
        case .unverified:
            "Unproven origin. Recall couldn’t verify these frames for sharing. Check Hidden Apps. For new recordings, turn on Save Screen Video and Steady Video Sampling."
        case .foreground:
            "Unproven origin. Recall couldn’t confirm which app was in front. Try an interval when you stayed in one app."
        case .otherDisplay:
            "Multiple displays. Another display was recorded within an hour of this time, so Recall can’t verify the active display."
        case .withheld:
            "No eligible image. No image passed all the recording and privacy checks. Try a different time."
        }
    }

    nonisolated static func fullAccessDisclosure(_ kind: VisualClientKind) -> String {
        let scope =
            switch kind {
            case .t3: "every T3 Code project where this server is added"
            case .claudeCode: "all your Claude Code projects"
            case .codex: "all your Codex projects"
            }
        return "Full access lets \(kind.displayName) get recorded screen images without asking. "
            + "Images show whatever was on screen, including passwords and messages. "
            + "They go to \(kind.displayName) and its model provider. "
            + "It applies to \(scope), only for sessions started by the launcher shown. "
            + "You can turn it off at any time."
    }

    func allowFullAccess(_ session: VisualSession) {
        let kind = session.kind
        refresh()
        let current = try? registrations.registration(for: kind)
        guard let current, current.id == session.registration, sessions.contains(session),
            let host = session.hostLabel
        else {
            say(kind, "This session changed or ended. Nothing was changed. Start a new session and try again.")
            return
        }
        if let grant = current.fullAccess {
            say(
                kind,
                Self.matches(grant, session.launcher)
                    ? "Full access is already on for \(host)."
                    : "Full access belongs to a different launcher. Choose Review Each Image first."
            )
            return
        }
        let grant = VisualImageGrant(
            team: session.launcher.team,
            identifier: session.launcher.identifier
        )
        guard save(grant, for: current) else { return }
        let saved = registered[kind]
        guard saved?.id == current.id, saved?.fullAccess == grant else {
            say(kind, "Recall couldn’t confirm the change. Check the current setting and try again.")
            return
        }
        say(
            kind,
            sessions.contains(session)
                ? "Full access is on for \(host). Nothing is sent until \(kind.displayName) asks for an image."
                : "Full access is on for \(host). That session has ended. The next one from it gets images without asking."
        )
    }

    func stopFullAccess(_ kind: VisualClientKind) {
        guard let current = try? registrations.registration(for: kind) else {
            refresh()
            say(kind, "\(kind.displayName) isn’t set up. Nothing can get images.")
            return
        }
        guard current.fullAccess != nil else {
            refresh()
            say(kind, "Full access is already off. Each image needs your review.")
            return
        }
        guard save(nil, for: current) else { return }
        say(
            kind,
            registered[kind]?.id == current.id && registered[kind]?.fullAccess == nil
                ? "Full access is off. Each image needs your review."
                : "Recall couldn’t confirm the change. Check the current setting and try again."
        )
    }

    private func save(_ grant: VisualImageGrant?, for registration: VisualRegistration) -> Bool {
        do {
            try registrations.setFullAccess(grant, for: registration)
        } catch {
            refresh()
            say(
                registration.kind,
                "Recall couldn’t change image access. Nothing was changed. Check the current setting and try again."
            )
            return false
        }
        permissionChanged(registration.id)
        refresh()
        return true
    }

    func end(_ session: VisualSession) {
        endSession(session.id)
        refresh()
        say(session.kind, "Session ended. To stop future sessions, choose Turn Off Images.")
    }

    func showSetup(_ kind: VisualClientKind) {
        do {
            let text = try setupText(kind)
            setup = (kind, text)
            if notice?.kind == kind { notice = nil }
        } catch {
            say(kind, "Recall couldn’t save the \(kind.displayName) setup. Try again.")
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
        let note: String
        do {
            try registrations.revoke(kind)
            note = Self.removedNote(kind)
        } catch {
            note = "Recall couldn’t turn off images for \(kind.displayName). Try again."
        }
        let ending = connections().filter { $0.client.kind == kind.rawValue }.map(\.session)
        ending.forEach(endSession)
        refresh()
        say(kind, note)
    }

    func closeSetup() {
        setup = nil
        refresh()
    }

    private func say(_ kind: VisualClientKind, _ text: String) {
        notice = (kind, text)
    }

    private static func matches(_ grant: VisualImageGrant, _ launcher: VisualCodeIdentity) -> Bool {
        grant.team == launcher.team && grant.identifier == launcher.identifier
    }

    static func label(_ grant: VisualImageGrant) -> String? {
        ShareRecipient.signed("\(grant.identifier) (\(grant.team))")
    }

    static func setupHeading(_ kind: VisualClientKind) -> String {
        switch kind {
        case .t3:
            "T3 Code setup. Add this MCP server in one T3 Code project. "
                + "Recall doesn’t change T3 Code settings."
        case .claudeCode:
            "Claude Code setup. Run this once in Terminal. It adds "
                + "\(VisualLaunch.serverName) for your user across Claude Code projects."
        case .codex:
            "Codex setup. Run this once in Terminal. It checks Codex’s MCP settings, then adds "
                + "\(VisualLaunch.serverName) for your Codex user across projects. "
                + VisualLaunch.codexTextAccess
                + " You can allow full image access when the first session connects."
        }
    }

    static func removedNote(_ kind: VisualClientKind) -> String {
        let removed =
            "Images are off for \(kind.displayName). Recall refuses its screen image sessions. "
        switch kind {
        case .t3, .claudeCode:
            return removed + "Also remove \(VisualLaunch.serverName) from its MCP settings."
        case .codex:
            return removed + "If the \(VisualLaunch.serverName) entry belongs to this setup, "
                + "also run codex mcp remove \(VisualLaunch.serverName)."
        }
    }
}
