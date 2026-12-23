import Foundation
import RecallKit

@MainActor
final class LocalUpdateMonitor {
    typealias Status = StagedUpdatePreview.Status

    enum Progress: Equatable {
        case checking
        case finished(Status)

        var isReady: Bool {
            if case .finished(.verified) = self { true } else { false }
        }
    }

    private let inspect: @Sendable () -> Status
    private let clock: () -> Date
    private var checking = false
    private var finished: Date?
    private var due = Date.distantPast

    init(inspect: @escaping @Sendable () -> Status, clock: @escaping () -> Date = Date.init) {
        self.inspect = inspect
        self.clock = clock
    }

    static func enrolled(in directory: URL) -> LocalUpdateMonitor? {
        guard
            let source = StagedUpdatePreview(
                info: Bundle.main.infoDictionary ?? [:],
                bundle: Bundle.main.bundleURL,
                dataDirectory: directory
            )
        else { return nil }
        return LocalUpdateMonitor(inspect: { source.inspectAndRecord() })
    }

    @discardableResult
    func refresh(manual: Bool, publish: @escaping @MainActor @Sendable (Progress) -> Void)
        -> Task<Void, Never>?
    {
        let start = clock()
        guard !checking, manual || start >= due || start < (finished ?? start) else { return nil }
        checking = true
        publish(.checking)
        return Task.detached(priority: .background) { [weak self, inspect] in
            let result = inspect()
            await self?.complete(result, started: start, publish: publish)
        }
    }

    private func complete(
        _ result: Status,
        started: Date,
        publish: @MainActor @Sendable (Progress) -> Void
    ) {
        let now = clock()
        checking = false
        finished = now
        var displayed = now >= started ? result : .unavailable
        switch displayed {
        case .empty:
            due = now.addingTimeInterval(60)
        case .onDisk, .unavailable:
            due = now.addingTimeInterval(300)
        case .verified(_, let checked, let expires):
            if checked < started || checked > now || expires <= now {
                displayed = .unavailable
                due = now.addingTimeInterval(60)
            } else {
                due = min(expires, now.addingTimeInterval(900))
            }
        }
        publish(.finished(displayed))
    }
}

extension AppDelegate {
    func checkLocalUpdate(manual: Bool = false) {
        guard let localUpdates, !controller.state.isAsleep, !controller.state.isAway,
            !awayGate.isAway, controller.state.updates == nil
        else { return }
        localUpdates.refresh(manual: manual) { [weak self] progress in
            guard let self, controller.state.localUpdate != progress else { return }
            controller.update { $0.localUpdate = progress }
        }
    }
}
