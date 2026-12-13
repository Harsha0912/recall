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
            if let last {
                switch last.transaction.step {
                case .updated, .rolledBack: break
                default: throw UpdateJournal.Failure.conflict
                }
            }
            let status = try coordinator.observe()
            guard case .running(let build, _) = status.runtime, build == segment.build,
                build.revision == activation.installed
            else { throw UpdateJournal.Failure.ineligible }
            let report = try assessment.assess(
                installed: installed,
                candidate: candidate,
                review: review,
                history: origin.history(after: last),
                trigger: .manual,
                benchmark: status.benchmark,
                now: start,
                schema: status.schema,
                paused: status.paused,
                safety: status.safety
            )
            let now = coordinator.now()
            guard case .eligible = report.decision, report.installed == build,
                try coordinator.observe() == status, now >= start
            else { throw UpdateJournal.Failure.ineligible }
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
