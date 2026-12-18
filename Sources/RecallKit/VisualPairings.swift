import Foundation

public struct VisualHost: Hashable, Sendable {
    public let team: String
    public let identifier: String

    public init?(team: String, identifier: String) {
        guard !team.isEmpty, !identifier.isEmpty else { return nil }
        self.team = team
        self.identifier = identifier
    }
}

public struct VisualSession: Equatable, Sendable, Identifiable {
    public enum State: Equatable, Sendable {
        case pending(code: String, until: Date)
        case paired(at: Date)
    }

    public let id: UUID
    public let kind: VisualClientKind
    public let registration: UUID
    public let host: VisualHost
    public let requested: Date
    public internal(set) var state: State
}

public enum VisualPairingRequest: Equatable, Sendable {
    case pending(code: String, until: Date)
    case paired
    case refused
}

public enum VisualPairOutcome: Equatable, Sendable {
    case paired(VisualSession)
    case noMatch
}

public final class VisualPairings: @unchecked Sendable {
    public static let lifetime: TimeInterval = 120
    public static let maximumPending = 4
    public static let maximumMisses = 5
    static let alphabet = Array("ABCDEFGHJKMNPQRSTVWXYZ23456789")
    public static let length = 8

    private let lock = NSLock()
    private let registrations: VisualRegistrations
    private let now: @Sendable () -> Date
    private let code: @Sendable () -> String
    private let onChange: @Sendable () -> Void
    private var table: [UUID: VisualSession] = [:]
    private var misses = 0

    public init(
        registrations: VisualRegistrations,
        now: @escaping @Sendable () -> Date = { Date() },
        code: @escaping @Sendable () -> String = VisualPairings.randomCode,
        onChange: @escaping @Sendable () -> Void = {}
    ) {
        self.registrations = registrations
        self.now = now
        self.code = code
        self.onChange = onChange
    }

    public static func randomCode() -> String {
        var generator = SystemRandomNumberGenerator()
        return String((0..<length).compactMap { _ in alphabet.randomElement(using: &generator) })
    }

    public static func normalized(_ text: String) -> String {
        String(text.uppercased().filter { $0.isLetter || $0.isNumber })
    }

    public var sessions: [VisualSession] {
        lock.withLock {
            prune(now())
            return table.values.sorted {
                ($0.requested, $0.id.uuidString) < ($1.requested, $1.id.uuidString)
            }
        }
    }

    public func request(
        session: UUID,
        kind: VisualClientKind,
        registration: UUID,
        host: VisualHost
    ) -> VisualPairingRequest {
        guard registrations.owner(of: registration) == kind else {
            remove { $0.matches(session, kind, registration, host) }
            return .refused
        }
        let (answer, changed): (VisualPairingRequest, Bool) = lock.withLock {
            let time = now()
            prune(time)
            if let known = table[session] {
                guard known.kind == kind, known.registration == registration, known.host == host
                else { return (.refused, false) }
                switch known.state {
                case .paired: return (.paired, false)
                case .pending(let code, let until):
                    return (.pending(code: code, until: until), false)
                }
            }
            let waiting = table.values.compactMap(\.pendingCode)
            guard waiting.count < Self.maximumPending,
                let fresh = (0..<8).lazy.map({ _ in self.code() })
                    .first(where: { Self.isCode($0) && !waiting.contains(Self.display($0)) })
            else { return (.refused, false) }
            let shown = Self.display(fresh)
            let until = time.addingTimeInterval(Self.lifetime)
            table[session] = VisualSession(
                id: session,
                kind: kind,
                registration: registration,
                host: host,
                requested: time,
                state: .pending(code: shown, until: until)
            )
            return (.pending(code: shown, until: until), true)
        }
        if changed, registrations.owner(of: registration) != kind {
            remove { $0.matches(session, kind, registration, host) }
            return .refused
        }
        if changed { onChange() }
        return answer
    }

    public func pair(code text: String) -> VisualPairOutcome {
        let key = Self.normalized(text)
        let (outcome, changed): (VisualPairOutcome, Bool) = lock.withLock {
            let time = now()
            prune(time)
            guard
                let match = table.values.first(where: {
                    $0.pendingCode.map(Self.normalized) == key
                })
            else {
                misses += 1
                guard misses >= Self.maximumMisses else { return (.noMatch, false) }
                misses = 0
                let before = table.count
                table = table.filter { $0.value.pendingCode == nil }
                return (.noMatch, table.count != before)
            }
            misses = 0
            var paired = match
            paired.state = .paired(at: time)
            table[match.id] = paired
            return (.paired(paired), true)
        }
        if case .paired(let session) = outcome,
            registrations.owner(of: session.registration) != session.kind
        {
            remove { $0.id == session.id }
            return .noMatch
        }
        if changed { onChange() }
        return outcome
    }

    public func isPaired(
        session: UUID,
        kind: VisualClientKind,
        registration: UUID,
        host: VisualHost
    ) -> Bool {
        let paired: Bool = lock.withLock {
            guard let known = table[session], known.matches(session, kind, registration, host),
                case .paired = known.state
            else { return false }
            return true
        }
        guard paired else { return false }
        guard registrations.owner(of: registration) == kind else {
            remove { $0.matches(session, kind, registration, host) }
            return false
        }
        return true
    }

    public func end(session: UUID) {
        remove { $0.id == session }
    }

    public func end(kind: VisualClientKind) {
        remove { $0.kind == kind }
    }

    public func endAll() {
        remove { _ in true }
    }

    private func remove(where match: (VisualSession) -> Bool) {
        let changed = lock.withLock {
            let before = table.count
            table = table.filter { !match($0.value) }
            return table.count != before
        }
        if changed { onChange() }
    }

    private func prune(_ time: Date) {
        table = table.filter {
            guard case .pending(_, let until) = $0.value.state else { return true }
            return until > time
        }
    }

    static func isCode(_ text: String) -> Bool {
        text.count == length && text.allSatisfy(alphabet.contains)
    }

    static func display(_ code: String) -> String {
        let half = code.index(code.startIndex, offsetBy: code.count / 2)
        return code[..<half] + "-" + code[half...]
    }
}

extension VisualSession {
    func matches(
        _ session: UUID,
        _ kind: VisualClientKind,
        _ registration: UUID,
        _ host: VisualHost
    ) -> Bool {
        id == session && self.kind == kind && self.registration == registration
            && self.host == host
    }

    public var pendingCode: String? {
        guard case .pending(let code, _) = state else { return nil }
        return code
    }
}
