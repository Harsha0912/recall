import Foundation

struct UpdateCadence {
    private static let retryDelay: TimeInterval = 5 * 60

    enum Trigger { case manual, daily }
    enum Failure: Error { case busy, discontinuity }

    struct State: Codable, Equatable {
        enum Daily: Codable, Equatable {
            case first
            case checked(Date)
        }

        enum Delay: Codable, Equatable {
            case none, retry(Date), baseline(Date)
        }

        var daily: Daily
        var lastObserved: Date
        var delay: Delay = .none
    }

    protocol History {
        func withExclusiveAccess<T>(
            _ body: (State?, (State) throws -> Void) throws -> T
        ) throws -> T
    }

    struct Evidence {
        let installed: URL
        let candidate: URL
        let review: UpdateAssessment.SignedReview?
        let releases: UpdateAssessment.History
        let benchmark: UpdateCheck.Benchmark
        let schema: Int?
        let paused: Bool
        let safety: UpdateTransaction.Safety
    }

    struct Outcome {
        let report: UpdateAssessment.Report?
        let nextDaily: Date
    }

    let assessment: UpdateAssessment
    let history: any History
    let now: () -> Date
    let evidence: () throws -> Evidence

    func check(_ trigger: Trigger) throws -> Outcome {
        try history.withExclusiveAccess { stored, save in
            guard let stored else { throw Failure.discontinuity }
            return try checkLocked(trigger, stored: stored, save: save)
        }
    }

    func checkLocked(
        _ trigger: Trigger,
        stored: State,
        save: (State) throws -> Void,
        reserve: ((UpdateAssessment.Report, UpdateCheck.Trigger, Date) throws -> Date)? = nil
    ) throws -> Outcome {
        var state = stored
        let start = now()
        func valid(_ date: Date) -> Bool {
            Int64(exactly: date.timeIntervalSince1970.rounded(.down)) != nil
                && date.addingTimeInterval(Self.retryDelay) > date
        }
        guard valid(start), valid(state.lastObserved), state.lastObserved <= start else {
            throw Failure.discontinuity
        }
        var last: Date?
        var due = start
        if case .checked(let date) = state.daily {
            guard valid(date), date <= state.lastObserved else { throw Failure.discontinuity }
            last = date
            due = max(due, date.addingTimeInterval(86_400))
        }
        switch state.delay {
        case .none: break
        case .retry(let retry):
            guard valid(retry), retry <= state.lastObserved.addingTimeInterval(Self.retryDelay)
            else { throw Failure.discontinuity }
            due = max(due, retry)
        case .baseline(let end):
            guard valid(end), end <= state.lastObserved.addingTimeInterval(86_400)
            else { throw Failure.discontinuity }
            due = max(due, end)
        }
        state.lastObserved = start
        if trigger == .daily {
            if start < due {
                if state != stored { try save(state) }
                return Outcome(report: nil, nextDaily: due)
            }
            state.delay = .retry(start.addingTimeInterval(Self.retryDelay))
            try save(state)
        }

        func completionTime() throws -> Date {
            let time = now()
            guard valid(time), time >= state.lastObserved else {
                try save(state)
                throw Failure.discontinuity
            }
            return time
        }

        let schedule: UpdateCheck.Trigger = trigger == .manual ? .manual : .daily(lastCheck: last)
        let input: Evidence
        let report: UpdateAssessment.Report
        do {
            input = try evidence()
            let time = now()
            guard valid(time), time >= start else { throw Failure.discontinuity }
            state.lastObserved = time
            report = try assessment.assess(
                installed: input.installed,
                candidate: input.candidate,
                review: input.review,
                history: input.releases,
                trigger: schedule,
                benchmark: input.benchmark,
                now: time,
                schema: input.schema,
                paused: input.paused,
                safety: input.safety
            )
            if case .eligible = report.decision, let reserve {
                let checked = try completionTime()
                state.lastObserved = checked
                if let expiry = input.review?.payload.expiresAt,
                    let seconds = Int64(exactly: checked.timeIntervalSince1970.rounded(.down)),
                    seconds < expiry
                {
                    let confirmed = try reserve(report, schedule, checked)
                    guard valid(confirmed), confirmed >= checked else {
                        throw Failure.discontinuity
                    }
                    state.lastObserved = confirmed
                }
            }
        } catch {
            let failed = try completionTime()
            state.lastObserved = failed
            if trigger == .daily {
                state.delay = .retry(failed.addingTimeInterval(Self.retryDelay))
            }
            try save(state)
            throw error
        }
        let time = try completionTime()
        state.lastObserved = time
        var decision = report.decision
        if case .eligible = decision {
            guard let expiry = input.review?.payload.expiresAt,
                let seconds = Int64(exactly: time.timeIntervalSince1970.rounded(.down))
            else { throw Failure.discontinuity }
            if seconds >= expiry { decision = .expired }
        }
        if trigger == .daily {
            switch decision {
            case .uncertain, .paused, .call, .unsafeCapture:
                due = time.addingTimeInterval(Self.retryDelay)
                state.delay = .retry(due)
            case .baseline, .notDue:
                guard let next = report.nextCheck else { throw Failure.discontinuity }
                due = max(time, next)
                state.delay = .baseline(due)
            default:
                due = time.addingTimeInterval(86_400)
                state.daily = .checked(time)
                state.delay = .none
            }
        } else {
            due = max(due, time, report.nextCheck ?? time)
        }
        try save(state)
        let result = UpdateAssessment.Report(
            installed: report.installed,
            candidate: report.candidate,
            decision: decision,
            nextCheck: trigger == .daily ? due : report.nextCheck
        )
        return Outcome(report: result, nextDaily: due)
    }
}
