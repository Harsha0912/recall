import Foundation
import Observation

struct MeetingOffer: Equatable {
    let id: UUID
    let endpoint: MeetingEndpoint

    var menuTitle: String {
        switch endpoint.app {
        case .zoom: "Mark Microphone Notes"
        case .meet: "Use My Microphone Only"
        case .teams, .webex: "Allow This App’s Audio During Call"
        }
    }

    var explanation: String {
        switch endpoint.app {
        case .zoom:
            "Use the microphone transcript already being recorded. Zoom sound stays off."
        case .meet:
            "Recall will use the microphone transcript already being recorded. The other people aren’t included yet."
        case .teams, .webex:
            "If the call is confirmed, Recall will add sound from this app, including other windows. Get everyone’s consent first."
        }
    }
}

struct MeetingReview: Equatable {
    let id: UUID
    let app: MeetingApp
    let start: Date
    let end: Date
    var noticed: Date?
}

enum MeetingNotice: String {
    case audioStopped = "Meeting audio stopped. Check recording access and exclusions."
    case notConfirmed = "Call not confirmed. Meeting audio stayed off."
    case microphone = "These notes need a working microphone."

    var menuTitle: String {
        switch self {
        case .audioStopped: "Meeting Audio Stopped…"
        case .notConfirmed: "Call Not Confirmed…"
        case .microphone: "Check Microphone…"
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
            return active.app.displayName
                + (active.app.usesMicrophoneOnly ? " · Microphone notes" : " · Meeting notes")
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
    private(set) var incompleteReviews: Set<UUID> = []
    var configured: Bool { !enabled.isEmpty }
    static let updateWaitsForSaving: Duration = .seconds(180)
    var savingCallEnd: Bool {
        savingEnd.map { clock() - $0.since < Self.updateWaitsForSaving } ?? false
    }
    var onStatus: (MeetingStatus) -> Void = { _ in }
    private let eligible: () -> Bool
    private let micAvailable: () -> Bool
    private let access: () -> @Sendable () -> MeetingAccess?
    private let save: (MeetingApp, MeetingPreference) -> Void
    private let renew: (MeetingEndpoint, Bool) -> Bool
    private let endAudio: () -> Void
    private let finishAudio: ((@escaping @Sendable (Bool) -> Void) -> () -> Void)?
    private let finishMicrophone: ((Date, Date, @escaping @Sendable (Bool) -> Void) -> () -> Void)?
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
    private var savingEnd:
        (id: UUID, app: MeetingApp, since: ContinuousClock.Instant, withdraw: () -> Void)?

    init(
        preferences: [MeetingApp: MeetingPreference],
        eligible: @escaping () -> Bool,
        micAvailable: @escaping () -> Bool = { true },
        access: @escaping () -> @Sendable () -> MeetingAccess? = { { nil } },
        save: @escaping (MeetingApp, MeetingPreference) -> Void,
        renew: @escaping (MeetingEndpoint, Bool) -> Bool,
        endAudio: @escaping () -> Void,
        finishAudio: ((@escaping @Sendable (Bool) -> Void) -> () -> Void)? = nil,
        finishMicrophone: ((Date, Date, @escaping @Sendable (Bool) -> Void) -> () -> Void)? = nil,
        now: @escaping () -> Date = Date.init,
        clock: @escaping () -> ContinuousClock.Instant = { .now },
        schedulesChecks: Bool = true
    ) {
        self.preferences = preferences.filter { !$0.key.usesMicrophoneOnly || $0.value == .ask }
        self.eligible = eligible
        self.micAvailable = micAvailable
        self.access = access
        self.save = save
        self.renew = renew
        self.endAudio = endAudio
        self.finishAudio = finishAudio
        self.finishMicrophone = finishMicrophone
        self.now = now
        self.clock = clock
        self.schedulesChecks = schedulesChecks
    }

    private var enabled: Set<MeetingApp> {
        Set(preferences.compactMap { $0.value == .off ? nil : $0.key })
    }

    func set(_ preference: MeetingPreference, for app: MeetingApp) {
        guard !closed, !app.usesMicrophoneOnly || preference != .always,
            (preferences[app] ?? .off) != preference
        else { return }
        let current = consent.active ?? consent.waiting ?? consent.prompt
        let promote = preferences[app] == .ask && preference == .always
        revision = UUID()
        preferences[app] = preference
        if savingEnd?.app == app, !promote { withdrawEnd() }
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

    func updateWait(
        callMode: Bool,
        onCall: @autoclosure () -> Bool,
        backupRemoval: Bool,
        libraryOpen: Bool,
        libraryFailed: Bool,
        workIdle: @autoclosure () -> Bool
    ) -> UpdateWait? {
        UpdateWait.app(
            callMode: callMode || status.inCall,
            onCall: onCall(),
            savingCall: savingCallEnd,
            backupRemoval: backupRemoval,
            libraryOpen: libraryOpen,
            libraryFailed: libraryFailed,
            workIdle: workIdle()
        )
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
        let access = access()
        let read = Task.detached(priority: .utility) {
            MeetingSignalReader(access: access).read(enabled: check.enabled)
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
                if endpoint.app.usesMicrophoneOnly && !micAvailable() {
                    interrupt(notice: .microphone)
                    return
                }
                consent.observe(signal, preferences: preferences)
                reconcile(fresh: false)
            case .none:
                consent.observe(.none, preferences: preferences)
                reconcile(fresh: false, callEnded: true)
            default:
                interrupt()
            }
            return
        }
        if case .possible(let endpoint) = signal, endpoint.app.usesMicrophoneOnly, !micAvailable() {
            interrupt(notice: .microphone)
            return
        }
        lastSignal = instant
        consent.observe(signal, preferences: preferences)
        reconcile(fresh: true, callEnded: true)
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

    private func withdrawEnd() {
        savingEnd?.withdraw()
        savingEnd = nil
    }

    private func interrupt(notice: MeetingNotice? = nil, forget: Bool = false) {
        withdrawEnd()
        revision = UUID()
        lastSignal = nil
        consent.interrupt()
        reconcile(fresh: false, notice: notice, forget: forget)
    }

    private func finishCall(_ review: MeetingReview?, app: MeetingApp) {
        let finish: (@escaping @Sendable (Bool) -> Void) -> () -> Void
        if app.usesMicrophoneOnly {
            guard let finishMicrophone, let review, let noticed = review.noticed else { return }
            finish = { finishMicrophone(review.start, noticed, $0) }
        } else if let finishAudio {
            finish = finishAudio
        } else {
            endAudio()
            return
        }
        let id = UUID()
        let withdraw = finish { [weak self] complete in
            Task { @MainActor in
                guard let self else { return }
                if self.savingEnd?.id == id { self.savingEnd = nil }
                guard let review else { return }
                if complete {
                    self.incompleteReviews.remove(review.id)
                } else {
                    self.incompleteReviews.insert(review.id)
                }
            }
        }
        savingEnd = (id, app, clock(), withdraw)
    }

    private func reconcile(
        fresh: Bool,
        notice: MeetingNotice? = nil,
        forget: Bool = false,
        callEnded: Bool = false
    ) {
        var next = status
        let instant = clock()
        let date = now()
        func finishActive(callEnded: Bool) {
            guard let active = next.active else { return }
            var review: MeetingReview?
            if let start, let end = lastSeen, end > start, end <= date {
                let ended = MeetingReview(
                    id: UUID(),
                    app: active.app,
                    start: start,
                    end: end,
                    noticed: active.app.usesMicrophoneOnly ? date : nil
                )
                next.previous = ended
                review = ended
            }
            if let review { incompleteReviews.insert(review.id) }
            if callEnded {
                finishCall(review, app: active.app)
            } else if !active.app.usesMicrophoneOnly {
                endAudio()
            }
            start = nil
            lastSeen = nil
            next.active = nil
        }
        if next.active != consent.active { finishActive(callEnded: callEnded) }
        if forget {
            incompleteReviews = []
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
            if !endpoint.app.usesMicrophoneOnly && !renew(endpoint, continuing) {
                if continuing { finishActive(callEnded: false) } else { endAudio() }
                revision = UUID()
                lastSignal = nil
                consent.interrupt()
                next.notice = .audioStopped
            } else {
                if !continuing { start = date }
                lastSeen = now()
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
