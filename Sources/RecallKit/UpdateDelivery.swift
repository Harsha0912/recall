import Foundation

struct UpdateDelivery {
    let offer: UpdateActivation.Offer
    private let receive: () throws -> UpdateCoordinator.Result?

    init(
        activation: UpdateActivation,
        coordinator: UpdateCoordinator,
        from origin: UpdateJournal.Origin,
        installed: URL,
        candidate: URL,
        review: UpdateAssessment.SignedReview,
        segment: UpdateTransaction.Segment,
        validateStage: @escaping () throws -> Void = {},
        idle: @escaping () throws -> Bool
    ) throws {
        let assessment = coordinator.assessment
        let history = UpdateCadenceHistory(
            directory: coordinator.directory,
            key: coordinator.key,
            assessment: assessment
        )
        let journal = UpdateJournal(
            directory: coordinator.directory,
            key: coordinator.key,
            assessment: assessment
        )
        let offer = try history.withExclusiveAccess { stored, _ in
            let start = coordinator.now()
            guard let stored, start >= stored.lastObserved else {
                throw UpdateCadence.Failure.discontinuity
            }
            let last = try journal.current()
            let releases = try origin.history(after: last)
            let expectedLaunch: UUID
            switch origin {
            case .bootstrap(_, let original): expectedLaunch = original
            case .continuing:
                guard let last, let active = last.transaction.activeLaunch
                else { throw UpdateJournal.Failure.conflict }
                switch last.transaction.step {
                case .updated(let change), .rolledBack(let change):
                    guard change.next == segment else { throw UpdateJournal.Failure.conflict }
                default: throw UpdateJournal.Failure.conflict
                }
                expectedLaunch = active
            }
            let status = try coordinator.observe()
            guard case .running(let build, let launch) = status.runtime, build == segment.build,
                build.revision == activation.installed,
                segment.start.timeIntervalSince1970.isFinite,
                segment.start <= start
            else { throw UpdateJournal.Failure.ineligible }
            guard launch == expectedLaunch else { throw UpdateJournal.Failure.conflict }
            let report = try assessment.assess(
                installed: installed,
                candidate: candidate,
                review: review,
                history: releases,
                trigger: .manual,
                benchmark: status.benchmark,
                now: start,
                schema: status.schema,
                paused: status.paused,
                safety: status.safety
            )
            guard case .eligible = report.decision, report.installed == build,
                try coordinator.observe() == status
            else { throw UpdateJournal.Failure.ineligible }
            try validateStage()
            let now = coordinator.now()
            guard try journal.current()?.id == last?.id else {
                throw UpdateJournal.Failure.conflict
            }
            guard now >= start else { throw UpdateJournal.Failure.ineligible }
            var due = now
            if case .checked(let date) = stored.daily {
                due = max(due, date.addingTimeInterval(86_400))
            }
            switch stored.delay {
            case .baseline(let end), .retry(let end): due = max(due, end)
            case .none: break
            }
            let expiry = Date(timeIntervalSince1970: Double(review.payload.expiresAt))
            return try activation.offer(
                candidate: report.candidate.revision,
                nextDaily: due,
                at: now,
                expires: min(expiry, now.addingTimeInterval(300))
            )
        }
        self.offer = offer
        receive = {
            guard let trigger = try activation.take(expected: offer.id, at: coordinator.now())
            else {
                return nil
            }
            if trigger == .daily, try !idle() { throw UpdateJournal.Failure.ineligible }
            try validateStage()
            return try coordinator.prepare(
                trigger == .manual ? .manual : .daily,
                from: origin,
                installed: installed,
                candidate: candidate,
                review: review,
                segment: segment
            )
        }
    }

    func prepareRequested() throws -> UpdateCoordinator.Result? {
        try receive()
    }
}
