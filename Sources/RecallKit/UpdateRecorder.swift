import Foundation

struct UpdateRecorder {
    enum Failure: Error { case notAuthorized, timedOut }

    struct Limits {
        var stop: TimeInterval = 30
        var launch: TimeInterval = 30
        var health: TimeInterval = 120
        var poll: TimeInterval = 0.5
    }

    struct Probe {
        let firstCapture: Date?
        let searchPassed: Bool
        let mcpPassed: Bool
    }

    let signalStop: ((UUID) throws -> Void)?
    let start: ((UpdateBuild, UUID) throws -> Void)?
    let runtime: () throws -> UpdateTransaction.Runtime
    let stoppedSource: () throws -> (launch: UUID, lastCapture: Date)
    let probe: (UUID) throws -> Probe
    let now: () -> Date
    let pause: (TimeInterval) -> Void
    var limits = Limits()

    static func disabled(
        runtime: @escaping () throws -> UpdateTransaction.Runtime,
        now: @escaping () -> Date
    ) -> UpdateRecorder {
        UpdateRecorder(
            signalStop: nil,
            start: nil,
            runtime: runtime,
            stoppedSource: { throw Failure.notAuthorized },
            probe: { _ in throw Failure.notAuthorized },
            now: now,
            pause: { _ in }
        )
    }

    var controllable: Bool { signalStop != nil && start != nil }

    private func wait(_ limit: TimeInterval, until done: () throws -> Bool) throws -> Bool {
        let begin = now()
        while true {
            if try done() { return true }
            let elapsed = now().timeIntervalSince(begin)
            guard elapsed.isFinite, elapsed >= 0, elapsed < limit else { return false }
            pause(limits.poll)
        }
    }

    func stop(_ launch: UUID) throws {
        guard let signalStop else { throw Failure.notAuthorized }
        guard case .running(_, let id) = try runtime(), id == launch else {
            throw UpdateJournal.Failure.ineligible
        }
        try signalStop(launch)
        guard try wait(limits.stop, until: { try runtime() == .stopped }) else {
            throw Failure.timedOut
        }
    }

    func launch(_ build: UpdateBuild, _ id: UUID) throws {
        guard let start, try runtime() == .stopped else {
            throw UpdateTransaction.LaunchFailure.notStarted
        }
        do {
            try start(build, id)
        } catch {
            throw UpdateTransaction.LaunchFailure.notStarted
        }
        let expected = UpdateTransaction.Runtime.running(build: build, launchID: id)
        guard try wait(limits.launch, until: { try runtime() == expected }) else {
            throw Failure.timedOut
        }
    }

    func health(_ id: UUID) throws -> UpdateTransaction.Health {
        var result = try probe(id)
        _ = try wait(limits.health) {
            result = try probe(id)
            return result.firstCapture != nil
        }
        return .init(
            launchID: id,
            firstCapture: result.firstCapture,
            searchPassed: result.searchPassed,
            mcpPassed: result.mcpPassed
        )
    }
}
