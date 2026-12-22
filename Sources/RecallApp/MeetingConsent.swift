nonisolated enum MeetingPreference: String, CaseIterable, Sendable {
    case off, ask, always
}

nonisolated struct MeetingConsent: Sendable {
    private(set) var prompt: MeetingEndpoint?
    private(set) var active: MeetingEndpoint?
    private(set) var waiting: MeetingEndpoint?

    private var preference: MeetingPreference = .off
    private(set) var confirmed = false
    private var suppressed: [MeetingEndpoint] = []

    init() {}

    private var current: MeetingEndpoint? {
        prompt ?? waiting ?? active
    }

    mutating func observe(_ signal: MeetingSignal, preferences: [MeetingApp: MeetingPreference]) {
        switch signal {
        case .none:
            self = MeetingConsent()
        case .uncertain:
            interrupt()
        case .possible(let endpoint), .confirmed(let endpoint):
            if let current, current != endpoint {
                stop()
            }
            guard !suppressed.contains(endpoint) else { return }

            let next = preferences[endpoint.app] ?? .off
            let isConfirmed = signal == .confirmed(endpoint)
            guard next != .off,
                !endpoint.app.asksEveryTime || next == .ask,
                !endpoint.app.usesMicrophoneOnly || !isConfirmed,
                !confirmed || isConfirmed,
                preference != .always || next == .always
            else {
                stop()
                return
            }

            confirmed = isConfirmed
            if next != preference {
                preference = next
                prompt = next == .ask ? endpoint : nil
                waiting = next == .always ? endpoint : nil
            }
            if confirmed, waiting == endpoint {
                waiting = nil
                active = endpoint
            }
        }
    }

    mutating func accept(_ endpoint: MeetingEndpoint) {
        guard prompt == endpoint else { return }
        prompt = nil
        if confirmed || endpoint.app.asksEveryTime {
            active = endpoint
        } else {
            waiting = endpoint
        }
    }

    mutating func decline(_ endpoint: MeetingEndpoint) {
        guard prompt == endpoint else { return }
        stop()
    }

    mutating func continueUnconfirmed() {
        confirmed = false
    }

    func isSuppressed(_ endpoint: MeetingEndpoint) -> Bool {
        suppressed.contains(endpoint)
    }

    mutating func interrupt() {
        stop()
    }

    mutating func stop() {
        guard let current else { return }
        suppressed.append(current)
        prompt = nil
        active = nil
        waiting = nil
        confirmed = false
        preference = .off
    }
}
