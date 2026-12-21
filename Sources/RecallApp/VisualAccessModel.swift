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
    case incompatible, unchecked, unproven, review, ready, denied
}

enum VisualSaved: Equatable {
    case unreadable
    case saved(VisualRegistration?)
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
    private(set) var unreadable: Set<VisualClientKind> = []
    private var noticeBasis: VisualSaved?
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
        var failed: Set<VisualClientKind> = []
        for kind in VisualClientKind.allCases {
            do {
                found[kind] = try registrations.registration(for: kind)
            } catch {
                failed.insert(kind)
            }
        }
        registered = found
        unreadable = failed
        let live = connections().compactMap(VisualSession.init)
            .sorted { $0.id.uuidString < $1.id.uuidString }
        sessions = live.filter { found[$0.kind]?.id == $0.registration }
        outdated = live.filter { found[$0.kind]?.id != $0.registration }
        let active = Set(sessions.map(\.id))
        imageHints = lookupIssues().filter { active.contains($0.key) }.mapValues(Self.hint)
        outcomes = outcomeSource().filter { active.contains($0.key) }
        let ready = Set(sessions.filter { state(of: $0) == .ready }.map(\.id))
        checks = checkSource().filter { ready.contains($0.key) }
        if let notice, noticeBasis != saved(notice.kind) {
            self.notice = nil
            noticeBasis = nil
        }
    }

    func saved(_ kind: VisualClientKind) -> VisualSaved {
        unreadable.contains(kind) ? .unreadable : .saved(registered[kind])
    }

    func sessions(for kind: VisualClientKind) -> [VisualSession] {
        (sessions + outdated).filter { $0.kind == kind }
    }

    func state(of session: VisualSession) -> VisualSessionState {
        guard !unreadable.contains(session.kind) else { return .unchecked }
        guard sessions.contains(session) else { return .incompatible }
        guard session.hostLabel != nil else { return .unproven }
        guard let grant = registered[session.kind]?.fullAccess else { return .review }
        return Self.matches(grant, session.launcher) ? .ready : .denied
    }

    func status(_ kind: VisualClientKind) -> VisualStatus {
        guard !unreadable.contains(kind) else {
            return VisualStatus(
                title:
                    "Recall can’t read the \(kind.displayName) image setting, so it can’t tell whether access is on. Until it can, Recall refuses \(kind.displayName) screen images.",
                next: "Choose Check Again. If it keeps failing, choose Turn Off Images."
            )
        }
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
                title:
                    "Ready. Sessions started by \(launcher ?? "this app") get images without asking. Recall checked this from the setting and session on this Mac. That check sends nothing.",
                next: read
                    ? nil
                    : "To confirm \(kind.displayName) can read images, ask it to check Recall image access."
            )
        }
        if states.contains(.denied) {
            return VisualStatus(
                title:
                    "Access denied. Full access belongs to \(launcher ?? "a different launcher"), not to the connected session.",
                next:
                    "Start the session from \(launcher ?? "that launcher"), or choose Review Each Image."
            )
        }
        if states.contains(.review) {
            return VisualStatus(
                title: "Connected. Each image waits for your approval in Recall.",
                next: "To skip the review, choose Allow Full Access on the session."
            )
        }
        return VisualStatus(
            title: "Connected, but Recall can’t verify which app started the session.",
            next: "End the session and start it again from \(kind.displayName)."
        )
    }

    nonisolated static func sessionNote(_ state: VisualSessionState) -> String {
        switch state {
        case .incompatible:
            "Uses an older setup. It can’t get images. End it and start a new session."
        case .unchecked:
            "Recall can’t read this app’s image setting, so this session can’t get images right now."
        case .unproven:
            "Unverified app. Recall can’t show who started this session, so it can’t get images."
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
            "The last image request ran out of time. No image from it was sent."
        case .revoked:
            "An access change stopped the last image request. No image from it was sent."
        case .cancelled:
            "The app replaced its last request with a new one."
        case .awaiting, .approved, .delivering, .sending, .disconnected:
            nil
        }
    }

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
            "Unverified recording. Recall couldn’t verify these saved frames for sharing. Check Hidden Apps. For new recordings, turn on Save Screen Video and Steady Video Sampling."
        case .foreground:
            "Unverified recording. Recall couldn’t confirm which app was in front. Try an interval when you stayed in one app."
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
        let current: VisualRegistration?
        do {
            current = try registrations.registration(for: kind)
        } catch {
            say(kind, Self.unreadNote(kind, "Nothing was changed."))
            return
        }
        guard let current, current.id == session.registration, sessions.contains(session),
            let host = session.hostLabel
        else {
            say(
                kind,
                "This session changed or ended. Nothing was changed. Start a new session and try again."
            )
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
        switch saved(kind) {
        case .unreadable:
            say(kind, Self.unreadNote(kind, "Recall can’t confirm the change."))
        case .saved(let entry) where entry?.id == current.id && entry?.fullAccess == grant:
            say(
                kind,
                sessions.contains(session)
                    ? "Full access is on for \(host). Nothing is sent until \(kind.displayName) asks for an image."
                    : "Full access is on for \(host). That session has ended. The next one from it gets images without asking."
            )
        case .saved:
            say(
                kind,
                "Recall couldn’t confirm the change. The setting changed again. Check it and try again."
            )
        }
    }

    func stopFullAccess(_ kind: VisualClientKind) {
        let current: VisualRegistration?
        do {
            current = try registrations.registration(for: kind)
        } catch {
            refresh()
            say(
                kind,
                Self.unreadNote(kind, "Recall can’t tell whether full access is on.")
                    + " To stop all \(kind.displayName) images, choose Turn Off Images."
            )
            return
        }
        guard let current else {
            refresh()
            say(kind, "Images are off for \(kind.displayName). Nothing was changed.")
            return
        }
        guard current.fullAccess != nil else {
            refresh()
            say(kind, "Full access is already off. Each image needs your review.")
            return
        }
        guard save(nil, for: current) else { return }
        switch saved(kind) {
        case .unreadable:
            say(kind, Self.unreadNote(kind, "Recall can’t confirm full access is off."))
        case .saved(let entry) where entry == nil || entry?.fullAccess == nil:
            say(
                kind,
                entry == nil
                    ? Self.removedNote(kind) : "Full access is off. Each image needs your review."
            )
        case .saved:
            say(
                kind,
                "Recall couldn’t confirm the change. The setting changed again. Check it and try again."
            )
        }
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
        refresh()
        guard !unreadable.contains(kind) else {
            say(kind, Self.unreadNote(kind, "Recall didn’t create a new setup."))
            return
        }
        do {
            let text = try setupText(kind)
            setup = (kind, text)
            refresh()
            if notice?.kind == kind {
                notice = nil
                noticeBasis = nil
            }
        } catch {
            refresh()
            say(kind, "Recall couldn’t save the \(kind.displayName) setup. Try again.")
        }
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
        var changed = true
        do {
            try registrations.revoke(kind)
        } catch {
            changed = false
        }
        let ending = connections().filter { $0.client.kind == kind.rawValue }.map(\.session)
        ending.forEach(endSession)
        refresh()
        switch (changed, saved(kind)) {
        case (true, .saved(.none)):
            say(kind, Self.removedNote(kind))
        case (_, .unreadable):
            say(
                kind,
                "Recall ended open \(kind.displayName) sessions. "
                    + Self.unreadNote(kind, "Recall can’t confirm images are off.")
            )
        default:
            say(
                kind,
                "Recall ended open \(kind.displayName) sessions but couldn’t confirm the setting is off. Choose Turn Off Images again."
            )
        }
    }

    func checkAgain() {
        refresh()
    }

    func closeSetup() {
        setup = nil
        refresh()
    }

    private func say(_ kind: VisualClientKind, _ text: String) {
        notice = (kind, text)
        noticeBasis = saved(kind)
    }

    nonisolated static func unreadNote(_ kind: VisualClientKind, _ outcome: String) -> String {
        "Recall can’t read the \(kind.displayName) image setting. \(outcome) "
            + "Recall refuses its screen images until it can read it. Choose Check Again."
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
