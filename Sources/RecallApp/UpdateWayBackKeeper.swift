import Foundation
import RecallKit

@MainActor
final class UpdateWayBackKeeper {
    private enum State: Equatable {
        case idle
        case saving
        case kept(hadLibrary: Bool)
        case failed(Date)
    }

    static let retryAfter: TimeInterval = 60

    static var runningVersion: String? {
        Bundle.main.infoDictionary?["CFBundleVersion"] as? String
    }

    var changed: () -> Void = {}
    private let clock: () -> Date
    private let save: @Sendable (Bool) throws -> Void
    private var state = State.idle

    init(
        clock: @escaping () -> Date = Date.init,
        save: @escaping @Sendable (Bool) throws -> Void
    ) {
        self.clock = clock
        self.save = save
    }

    convenience init(store: UpdateWayBack, bundle: URL = Bundle.main.bundleURL) {
        self.init { hadLibrary in
            try store.prepare(
                bundle: bundle.resolvingSymlinksInPath(),
                owner: getpid(),
                hadLibrary: hadLibrary,
                now: Date()
            )
        }
    }

    func wait(hadLibrary: Bool) -> UpdateWait? {
        switch state {
        case .kept(hadLibrary): return nil
        case .saving: return .savingWayBack
        case .failed(let at) where abs(clock().timeIntervalSince(at)) < Self.retryAfter:
            return .noWayBack
        case .idle, .kept, .failed: break
        }
        state = .saving
        let save = save
        Task {
            let kept = await Task.detached(priority: .userInitiated) {
                (try? save(hadLibrary)) != nil
            }.value
            state = kept ? .kept(hadLibrary: hadLibrary) : .failed(clock())
            changed()
        }
        return .savingWayBack
    }
}
