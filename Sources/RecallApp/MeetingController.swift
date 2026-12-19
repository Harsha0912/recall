import Foundation
import Observation

struct MeetingOffer: Equatable {
    let id: UUID
    let endpoint: MeetingEndpoint
}

struct MeetingReview: Equatable {
    let id: UUID
    let app: MeetingApp
    let start: Date
    let end: Date
}

enum MeetingNotice: String {
    case audioStopped = "Meeting audio stopped. Check recording access and exclusions."
    case notConfirmed = "Call not confirmed. Meeting audio stayed off."
    case microphone = "Zoom notes need a working microphone."

    var menuTitle: String {
        switch self {
        case .audioStopped: "Meeting Audio Stopped…"
        case .notConfirmed: "Call Not Confirmed…"
        case .microphone: "Check Zoom Microphone…"
        }
    }
}

struct MeetingStatus: Equatable {
    var offer: MeetingOffer?
    var waiting: MeetingEndpoint?
    var active: MeetingEndpoint?
    var episode: UUID?
    var previous: MeetingReview?
    var notice: MeetingNotice?

    var inCall: Bool { active != nil || waiting != nil }

    var caption: String? {
        if let active {
            return active.app == .zoom
                ? "Zoom · Microphone notes" : "\(active.app.displayName) · Meeting notes"
        }
        if let waiting { return "Waiting for \(waiting.app.displayName)" }
        return notice?.rawValue
    }
}

@MainActor
@Observable
final class MeetingController {
    struct Check {
        let id = UUID()
        let revision: UUID
        let enabled: Set<MeetingApp>
        let started: ContinuousClock.Instant
    }

    private(set) var preferences: [MeetingApp: MeetingPreference]
    private(set) var status = MeetingStatus()
    private(set) var monitoring = false
    var configured: Bool { !enabled.isEmpty }
    var onStatus: (MeetingStatus) -> Void = { _ in }
    private let eligible: () -> Bool
    private let micAvailable: () -> Bool
    private let save: (MeetingApp, MeetingPreference) -> Void
    private let renew: (MeetingEndpoint, Bool) -> Bool
    private let endAudio: () -> Void
    private let now: () -> Date
    private let clock: () -> ContinuousClock.Instant
    private let schedulesChecks: Bool
    private var consent = MeetingConsent()
    private var revision = UUID()
    private var outstanding: Check?
    private var lastSignal: ContinuousClock.Instant?
    private var offerSince: ContinuousClock.Instant?
    private var waitingSince: ContinuousClock.Instant?
    private var start: Date?
    private var lastSeen: Date?
    private var loop: Task<Void, Never>?
    private var closed = false

    init(
        preferences: [MeetingApp: MeetingPreference],
        eligible: @escaping () -> Bool,
        micAvailable: @escaping () -> Bool = { true },
        save: @escaping (MeetingApp, MeetingPreference) -> Void,
        renew: @escaping (MeetingEndpoint, Bool) -> Bool,
        endAudio: @escaping () -> Void,
        now: @escaping () -> Date = Date.init,
        clock: @escaping () -> ContinuousClock.Instant = { .now },
        schedulesChecks: Bool = true
    ) {
        self.preferences = preferences.filter { $0.key != .zoom || $0.value == .ask }
        self.eligible = eligible
        self.micAvailable = micAvailable
        self.save = save
        self.renew = renew
        self.endAudio = endAudio
        self.now = now
        self.clock = clock
        self.schedulesChecks = schedulesChecks
    }

    private var enabled: Set<MeetingApp> {
        Set(preferences.compactMap { $0.value == .off ? nil : $0.key })
    }

    func set(_ preference: MeetingPreference, for app: MeetingApp) {
        guard !closed, app != .zoom || preference != .always,
            (preferences[app] ?? .off) != preference
        else { return }
        let current = consent.active ?? consent.waiting ?? consent.prompt
        let promote = preferences[app] == .ask && preference == .always
        revision = UUID()
        preferences[app] = preference
        if current?.app == app {
            if promote {
                if let pending = consent.prompt { consent.accept(pending) }
                reconcile(fresh: false)
            } else {
                interrupt()
            }
        }
        save(app, preference)
        refresh()
    }

    func refresh() {
        guard !closed, !enabled.isEmpty, eligible() else {
            monitoring = false
            if loop != nil || status.offer != nil || status.inCall || consent.waiting != nil {
                suspend()
            }
            return
        }
        monitoring = true
        guard schedulesChecks, loop == nil else { return }
        loop = Task { [weak self] in
            while !Task.isCancelled {
                guard self != nil else { return }
                self?.sample()
                try? await Task.sleep(for: .seconds(1))
            }
        }
    }

    private func sample() {
        guard let check = beginCheck() else { return }
        let read = Task.detached(priority: .utility) {
            MeetingSignalReader().read(enabled: check.enabled)
        }
        Task { [weak self] in
            let answer = await read.value
            self?.complete(check, signal: answer)
        }
    }

    func beginCheck() -> Check? {
        let apps = enabled
        guard !closed, !apps.isEmpty, eligible() else {
            suspend()
            return nil
        }
        let instant = clock()
        if let lastSignal, instant - lastSignal >= .milliseconds(2400) {
            interrupt()
        }
        if let offered = status.offer, let offerSince, instant - offerSince >= .seconds(25) {
            respond(to: offered, accept: false)
        }
        if let waitingSince, instant - waitingSince >= .seconds(120) {
            interrupt(notice: .notConfirmed)
        }
        guard outstanding == nil else { return nil }
        let check = Check(revision: revision, enabled: apps, started: instant)
        outstanding = check
        return check
    }

    func complete(_ check: Check, signal: MeetingSignal) {
        guard outstanding?.id == check.id else { return }
        outstanding = nil
        guard !closed else { return }
        guard eligible() else { suspend(); return }
        let instant = clock()
        if instant - check.started >= .seconds(1)
            || lastSignal.map({ instant - $0 >= .milliseconds(2400) }) == true
        {
            interrupt()
            return
        }
        if let waitingSince, instant - waitingSince >= .seconds(120) {
            interrupt(notice: .notConfirmed)
            return
        }
        if check.revision != revision {
            guard let expected = consent.active ?? consent.waiting ?? consent.prompt else { return }
            switch signal {
            case .confirmed(let endpoint) where endpoint == expected:
                return
            case .possible(let endpoint) where endpoint == expected:
                if endpoint.app == .zoom && !micAvailable() {
                    interrupt(notice: .microphone)
                    return
                }
                consent.observe(signal, preferences: preferences)
                reconcile(fresh: false)
            case .none:
                consent.observe(.none, preferences: preferences)
                reconcile(fresh: false)
            default:
                interrupt()
            }
            return
        }
        if case .possible(let endpoint) = signal, endpoint.app == .zoom, !micAvailable() {
            interrupt(notice: .microphone)
            return
        }
        lastSignal = instant
        consent.observe(signal, preferences: preferences)
        reconcile(fresh: true)
    }

    func respond(to offer: MeetingOffer, accept: Bool) {
        guard !closed, status.offer == offer, consent.prompt == offer.endpoint else { return }
        guard eligible(), let lastSignal, clock() - lastSignal < .milliseconds(2400),
            let offerSince, clock() - offerSince < .seconds(25), accept
        else {
            consent.decline(offer.endpoint)
            revision = UUID()
            reconcile(fresh: false)
            return
        }
        revision = UUID()
        consent.accept(offer.endpoint)
        reconcile(fresh: false)
    }

    func stop(_ episode: UUID) {
        guard status.episode == episode else { return }
        interrupt()
    }

    func suspend(forget: Bool = false) {
        monitoring = false
        loop?.cancel()
        loop = nil
        interrupt(forget: forget)
    }

    func shutdown() {
        closed = true
        suspend(forget: true)
    }

    private func interrupt(notice: MeetingNotice? = nil, forget: Bool = false) {
        revision = UUID()
        lastSignal = nil
        consent.interrupt()
        reconcile(fresh: false, notice: notice, forget: forget)
    }

    private func reconcile(fresh: Bool, notice: MeetingNotice? = nil, forget: Bool = false) {
        var next = status
        let instant = clock()
        let date = now()
        func finishActive() {
            guard let active = next.active else { return }
            if active.app != .zoom { endAudio() }
            if let start, let end = lastSeen, end > start, end <= date {
                next.previous = MeetingReview(id: UUID(), app: active.app, start: start, end: end)
            }
            start = nil
            lastSeen = nil
            next.active = nil
        }
        if next.active != consent.active { finishActive() }
        if forget {
            next.previous = nil
            next.notice = nil
        }
        if next.offer?.endpoint != consent.prompt {
            next.offer = consent.prompt.map { MeetingOffer(id: UUID(), endpoint: $0) }
            offerSince = next.offer == nil ? nil : instant
        }
        if let notice { next.notice = notice }
        if next.offer != nil || enabled.isEmpty { next.notice = nil }
        if let endpoint = consent.active, fresh {
            let continuing = next.active == endpoint
            if endpoint.app != .zoom && !renew(endpoint, continuing) {
                if continuing { finishActive() } else { endAudio() }
                revision = UUID()
                lastSignal = nil
                consent.interrupt()
                next.notice = .audioStopped
            } else {
                if !continuing { start = date }
                lastSeen = date
                next.active = endpoint
                next.notice = nil
            }
        }
        let pending = consent.waiting ?? (next.active == nil ? consent.active : nil)
        next.waiting = pending.flatMap { preferences[$0.app] == .ask ? $0 : nil }
        if next.waiting != status.waiting { waitingSince = next.waiting == nil ? nil : instant }
        if next.inCall {
            if !status.inCall || (status.active ?? status.waiting) != (next.active ?? next.waiting)
            {
                next.episode = UUID()
            }
        } else {
            next.episode = nil
        }
        if next != status {
            status = next
            onStatus(next)
        }
    }
}
