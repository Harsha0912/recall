import AppKit
import Foundation
import IOKit.pwr_mgt

nonisolated enum MeetingApp: String, CaseIterable, Sendable, Hashable {
    case teams
    case zoom
    case webex
    case meet

    var displayName: String {
        switch self {
        case .teams: "Microsoft Teams"
        case .zoom: "Zoom"
        case .webex: "Webex"
        case .meet: "Google Meet"
        }
    }

    var bundleID: String? {
        switch self {
        case .teams: "com.microsoft.teams2"
        case .zoom: "us.zoom.xos"
        case .webex: "Cisco-Systems.Spark"
        case .meet: nil
        }
    }

    var asksEveryTime: Bool { self == .zoom || self == .meet }

    var callAssertionName: String? {
        switch self {
        case .teams: "Microsoft Teams Call in progress"
        case .webex: "On a call"
        case .zoom, .meet: nil
        }
    }
}

nonisolated struct MeetingEndpoint: Equatable, Sendable {
    let app: MeetingApp
    let pid: Int32

    var bundleID: String? {
        if let known = app.bundleID { return known }
        return NSRunningApplication(processIdentifier: pid)?.bundleIdentifier.flatMap {
            MeetBrowser(rawValue: $0)?.rawValue
        }
    }
}

nonisolated enum MeetingSignal: Equatable, Sendable {
    case none
    case uncertain
    case possible(MeetingEndpoint)
    case confirmed(MeetingEndpoint)

    var unconfirmed: MeetingSignal {
        if case .confirmed(let endpoint) = self { .possible(endpoint) } else { self }
    }
}

nonisolated struct MeetingSignalProcess: Equatable, Sendable {
    let endpoint: MeetingEndpoint
    let input: Bool
    let output: Bool
}

nonisolated struct MeetingSignalAssertion: Equatable, Sendable {
    let pid: Int32
    let name: String
    let type: String
    let level: Int
}

nonisolated struct MeetingSignalSnapshot: Equatable, Sendable {
    let processes: [MeetingSignalProcess]
    let assertions: [MeetingSignalAssertion]
    var meetCall: Int32?
    var zoomCalls: [Int32] = []
}

nonisolated struct MeetingSignalReader: Sendable {
    private let sample: @Sendable (Set<MeetingApp>) -> MeetingSignalSnapshot?

    init() {
        sample = { MeetingSignalHardware.sample(enabled: $0) }
    }

    init(sample: @escaping @Sendable () -> MeetingSignalSnapshot?) {
        self.sample = { _ in sample() }
    }

    func read(enabled: Set<MeetingApp>) -> MeetingSignal {
        guard !enabled.isEmpty else { return .uncertain }
        let clock = ContinuousClock()
        let start = clock.now
        guard let first = sample(enabled), let second = sample(enabled),
            first.processes == second.processes, first.assertions == second.assertions,
            first.meetCall == second.meetCall,
            start.duration(to: clock.now) < .seconds(1)
        else { return .uncertain }
        let active = first.processes.filter { $0.input || $0.output }
        let candidates = active.filter { enabled.contains($0.endpoint.app) && $0.input }
        let callAssertions = first.assertions.filter { assertion in
            assertion.level != Int(kIOPMAssertionLevelOff)
                && MeetingApp.allCases.contains { $0.callAssertionName == assertion.name }
        }
        guard !candidates.isEmpty else {
            return active.isEmpty && callAssertions.isEmpty ? .none : .uncertain
        }
        guard active.count == 1, let candidate = candidates.first else { return .uncertain }
        let endpoint = candidate.endpoint
        if endpoint.app == .meet {
            return first.meetCall == endpoint.pid && callAssertions.isEmpty
                ? .confirmed(endpoint) : .uncertain
        }
        guard let expected = endpoint.app.callAssertionName else {
            let calls = [first.zoomCalls, second.zoomCalls]
            return calls.allSatisfy { $0 == [endpoint.pid] } && callAssertions.isEmpty
                ? .confirmed(endpoint) : .possible(endpoint)
        }
        guard !callAssertions.isEmpty else { return .possible(endpoint) }
        guard callAssertions.count == 1, let assertion = callAssertions.first,
            assertion.level == Int(kIOPMAssertionLevelOn),
            assertion.pid == endpoint.pid, assertion.name == expected,
            assertion.type == "PreventUserIdleDisplaySleep", candidate.output
        else { return .uncertain }
        return .confirmed(endpoint)
    }
}
