import Foundation
import Observation
import RecallAudio

struct MeetingOffer: Equatable {
    let id: UUID
    let endpoint: MeetingEndpoint

    var menuTitle: String {
        switch endpoint.app {
        case .meet: "Record All Browser Sound During Call"
        case .teams, .webex, .zoom: "Allow This App’s Audio During Call"
        }
    }

    var explanation: String {
        switch endpoint.app {
        case .zoom:
            "Recall will use your microphone notes. If the call is confirmed, it will add Zoom’s sound, including other windows. Get everyone’s consent first."
        case .meet:
            "Recall will record sound from every tab in this browser, not only Meet, until the call ends. Another call in this browser can keep it going. If Recall sees a private window in it, it uses only your microphone. Get everyone’s consent first."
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
    var microphoneOnly = false
    var soundLost = false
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
    var microphoneOnly = false
    var episode: UUID?
    var previous: MeetingReview?
    var notice: MeetingNotice?

    var inCall: Bool { active != nil || waiting != nil }

    var caption: String? {
        if let active {
            if microphoneOnly { return active.app.displayName + " · Microphone notes" }
            return active.app.displayName
                + (active.app == .meet ? " · Recording all browser sound" : " · Meeting notes")
        }
        if let waiting { return "Waiting for \(waiting.app.displayName)" }
        return notice?.rawValue
    }
}

@MainActor
@Observable
final class MeetingController {
    private enum Sound {
        case off, on, refused, lost

        var gaveUp: Bool { self == .refused || self == .lost }
    }

    private struct Loss {
        let range: ClosedRange<Date>
        let least: TimeInterval

        func affects(_ call: ClosedRange<Date>) -> Bool {
            range.overlaps(call) && range.clamped(to: call).length >= least
        }
    }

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
    private let save: (MeetingApp, MeetingPreference) -> Void
    private let renew: (MeetingEndpoint, Bool) -> Bool
    private let endAudio: () -> Void
    private let finishAudio: ((@escaping @Sendable (Bool) -> Void) -> () -> Void)?
    private let finishMicrophone: ((Date, @escaping @Sendable (Bool) -> Void) -> () -> Void)?
    private let microphoneGap: () -> ClosedRange<Date>?
    private let now: () -> Date
    private let clock: () -> ContinuousClock.Instant
    private let schedulesChecks: Bool
    private var consent = MeetingConsent()
    private var revision = UUID()
    private var outstanding: Check?
    private var lastSignal: ContinuousClock.Instant?
    private var offerSince: ContinuousClock.Instant?
    private var closedCards: [UUID: MeetingEndpoint] = [:]
    private var waitingSince: ContinuousClock.Instant?
    private var start: Date?
    private var lastSeen: Date?
    private var sound = Sound.off
    private var loop: Task<Void, Never>?
    private var closed = false
<<<<<<< 023982c910d5ddf22334ad36633489d106145798
    private var losses: [Loss] = []
    private static let mostLosses = 256
    private var savingEnd: (id: UUID, app: MeetingApp, episode: UUID?, withdraw: () -> Void)?
=======
    private var savingEnd:
        (id: UUID, app: MeetingApp, since: ContinuousClock.Instant, withdraw: () -> Void)?
>>>>>>> bb2b84eca7dd679aa0b2781af4e073731645ed90

    init(
        preferences: [MeetingApp: MeetingPreference],
        eligible: @escaping () -> Bool,
        micAvailable: @escaping () -> Bool = { true },
        save: @escaping (MeetingApp, MeetingPreference) -> Void,
        renew: @escaping (MeetingEndpoint, Bool) -> Bool,
        endAudio: @escaping () -> Void,
        finishAudio: ((@escaping @Sendable (Bool) -> Void) -> () -> Void)? = nil,
        finishMicrophone: ((Date, @escaping @Sendable (Bool) -> Void) -> () -> Void)? = nil,
        microphoneGap: @escaping () -> ClosedRange<Date>? = { nil },
        now: @escaping () -> Date = Date.init,
        clock: @escaping () -> ContinuousClock.Instant = { .now },
        schedulesChecks: Bool = true
    ) {
        self.preferences = preferences.filter { !$0.key.asksEveryTime || $0.value == .ask }
        self.eligible = eligible
        self.micAvailable = micAvailable
        self.save = save
        self.renew = renew
        self.endAudio = endAudio
        self.finishAudio = finishAudio
        self.finishMicrophone = finishMicrophone
        self.microphoneGap = microphoneGap
        self.now = now
        self.clock = clock
        self.schedulesChecks = schedulesChecks
    }

    private var enabled: Set<MeetingApp> {
        Set(preferences.compactMap { $0.value == .off ? nil : $0.key })
    }

    func set(_ preference: MeetingPreference, for app: MeetingApp) {
        guard !closed, !app.asksEveryTime || preference != .always,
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
            interrupt(lapsing: true)
        }
        if let offered = status.offer, let offerSince, instant - offerSince >= .seconds(25) {
            if consent.confirmed {
                consent.decline(offered.endpoint)
            } else {
                consent.lapse()
            }
            revision = UUID()
            reconcile(fresh: false)
        }
        if let waitingSince, instant - waitingSince >= .seconds(120) {
            interrupt(notice: .notConfirmed, lapsing: true)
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
        let settled = sound.gaveUp && signal == consent.active.map { .confirmed($0) }
        let signal = settled ? signal.unconfirmed : signal
        let instant = clock()
        if instant - check.started >= .seconds(1)
            || lastSignal.map({ instant - $0 >= .milliseconds(2400) }) == true
        {
            interrupt(lapsing: true)
            return
        }
        if let waitingSince, instant - waitingSince >= .seconds(120) {
            interrupt(notice: .notConfirmed, lapsing: true)
            return
        }
        if check.revision != revision {
            guard let expected = consent.active ?? consent.waiting ?? consent.prompt else { return }
            switch signal {
            case .confirmed(let endpoint) where endpoint == expected:
                return
            case .possible(let endpoint) where endpoint == expected:
                if needsMicrophone(endpoint) {
                    interrupt(notice: .microphone, lapsing: true)
                    return
                }
                consent.observe(signal, preferences: preferences)
                reconcile(fresh: false)
            case .none:
                consent.observe(.none, preferences: preferences)
                reconcile(fresh: false, callEnded: true)
                closedCards = [:]
            default:
                interrupt(lapsing: signal == .uncertain)
            }
            return
        }
        switch signal {
        case .possible(let endpoint) where needsMicrophone(endpoint):
            interrupt(notice: .microphone, lapsing: true)
            return
        default: break
        }
        lastSignal = instant
        let wasConfirmed = consent.confirmed
        consent.observe(signal, preferences: preferences)
        reconcile(fresh: true, callEnded: true)
        if status.offer != nil, consent.confirmed, !wasConfirmed { offerSince = instant }
        if signal == .none { closedCards = [:] }
    }

    private func needsMicrophone(_ endpoint: MeetingEndpoint) -> Bool {
        endpoint.app.asksEveryTime && sound != .on && !consent.isSuppressed(endpoint)
            && !micAvailable()
    }

    func respond(to offer: MeetingOffer, accept: Bool) {
        guard !closed else { return }
        guard status.offer == offer, consent.prompt == offer.endpoint else {
            if !accept { refuse(closedCard: offer.id) }
            return
        }
        let available = eligible()
        guard available, let lastSignal, clock() - lastSignal < .milliseconds(2400),
            let offerSince, clock() - offerSince < .seconds(25), accept
        else {
            if available, accept {
                consent.lapse()
            } else {
                consent.decline(offer.endpoint)
            }
            revision = UUID()
            reconcile(fresh: false)
            return
        }
        revision = UUID()
        consent.accept(offer.endpoint)
        reconcile(fresh: false)
    }

    func stop(_ episode: UUID) {
        let notes = consent.active ?? consent.waiting
        guard status.episode == episode || (notes != nil && notes == closedCards[episode]) else {
            if savingEnd?.episode == episode { withdrawEnd() }
            refuse(closedCard: episode)
            return
        }
        interrupt()
    }

    private func refuse(closedCard: UUID) {
        guard !closed, let endpoint = closedCards[closedCard] else { return }
        revision = UUID()
        consent.refuseOffers(for: endpoint)
        reconcile(fresh: false)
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

    private func interrupt(
        notice: MeetingNotice? = nil,
        forget: Bool = false,
        lapsing: Bool = false
    ) {
        withdrawEnd()
        revision = UUID()
        lastSignal = nil
        if lapsing {
            consent.lapse()
        } else {
            consent.interrupt()
        }
        reconcile(fresh: false, notice: notice, forget: forget)
    }

    func audioLost(_ range: ClosedRange<Date>) { lose(Loss(range: range, least: 0)) }

    func microphoneMissed(_ range: ClosedRange<Date>) {
        lose(Loss(range: range, least: AudioRecorder.shortestMicrophoneGap))
    }

    private func lose(_ loss: Loss) {
        losses = losses.suffix(Self.mostLosses - 1) + [loss]
        if let review = status.previous { markLostSound(in: review) }
    }

    private func missesSound(_ review: MeetingReview) -> Bool {
        losses.contains { $0.affects(review.start...review.end) }
    }

    private func markLostSound(in review: MeetingReview) {
        if missesSound(review) { incompleteReviews.insert(review.id) }
    }

    private func finishCall(_ review: MeetingReview?, app: MeetingApp) {
        let finish: (@escaping @Sendable (Bool) -> Void) -> () -> Void
        switch sound {
        case .on:
            guard let finishAudio else {
                endAudio()
                return
            }
            finish = finishAudio
        case .off, .refused:
            guard let finishMicrophone, let noticed = review?.noticed else { return }
            finish = { finishMicrophone(noticed, $0) }
        case .lost: return
        }
        let id = UUID()
        let withdraw = finish { [weak self] complete in
            Task { @MainActor in
                guard let self else { return }
                if self.savingEnd?.id == id { self.savingEnd = nil }
                guard let review else { return }
                if complete, !self.missesSound(review) {
                    self.incompleteReviews.remove(review.id)
                } else {
                    self.incompleteReviews.insert(review.id)
                }
            }
        }
<<<<<<< 023982c910d5ddf22334ad36633489d106145798
        savingEnd = (id, app, status.episode, withdraw)
=======
        savingEnd = (id, app, clock(), withdraw)
>>>>>>> bb2b84eca7dd679aa0b2781af4e073731645ed90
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
                    noticed: sound == .off || sound == .refused ? date : nil,
                    microphoneOnly: sound == .off || sound == .refused,
                    soundLost: sound == .lost
                )
                next.previous = ended
                review = ended
                if let gap = microphoneGap() { microphoneMissed(gap) }
            }
            if let review { incompleteReviews.insert(review.id) }
            if callEnded {
                finishCall(review, app: active.app)
            } else if sound == .on {
                endAudio()
            }
            start = nil
            lastSeen = nil
            sound = .off
            next.active = nil
            next.microphoneOnly = false
        }
        if next.active != consent.active { finishActive(callEnded: callEnded) }
        if forget {
            incompleteReviews = []
            losses = []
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
            let wantsSound =
                !endpoint.app.asksEveryTime || (consent.confirmed && !sound.gaveUp)
            let wasHeard = sound == .on
            let heard = wantsSound && renew(endpoint, wasHeard)
            if heard { sound = .on }
            if wantsSound, !heard, endpoint.app.asksEveryTime, micAvailable() {
                sound = wasHeard ? .lost : .refused
                consent.continueUnconfirmed()
                endAudio()
            }
            if wantsSound, !heard, !sound.gaveUp {
                if continuing { finishActive(callEnded: false) }
                if !continuing || !wasHeard { endAudio() }
                revision = UUID()
                lastSignal = nil
                consent.interrupt()
                next.notice = .audioStopped
            } else {
                if !continuing { start = date }
                lastSeen = now()
                next.active = endpoint
                next.microphoneOnly = !heard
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
        if let offer = status.offer, offer != next.offer {
            closedCards[offer.id] = offer.endpoint
        }
        if let episode = status.episode, episode != next.episode {
            closedCards[episode] = status.active ?? status.waiting
        }
        if next != status {
            status = next
            onStatus(next)
        }
    }
}

extension ClosedRange<Date> {
    fileprivate var length: TimeInterval { upperBound.timeIntervalSince(lowerBound) }
}
