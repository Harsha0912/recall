import AppKit
import RecallKit

@MainActor
final class UpdateWayBackKeeper {
    private enum State: Equatable {
        case idle
        case saving
        case kept(hadLibrary: Bool, code: Data)
        case failed(Date)
    }

    static let retryAfter: TimeInterval = 60

    static var runningVersion: String? {
        Bundle.main.infoDictionary?["CFBundleVersion"] as? String
    }

    var changed: () -> Void = {}
    private let clock: () -> Date
    private let stillKept: () -> Bool
    private let save: @Sendable (Bool) throws -> Data
    private var state = State.idle

    init(
        clock: @escaping () -> Date = Date.init,
        stillKept: @escaping () -> Bool = { true },
        save: @escaping @Sendable (Bool) throws -> Data
    ) {
        self.clock = clock
        self.stillKept = stillKept
        self.save = save
    }

    convenience init(store: UpdateWayBack, bundle: URL = Bundle.main.bundleURL) {
        self.init(stillKept: { access(store.command.path, X_OK) == 0 }) { hadLibrary in
            try store.prepare(
                bundle: bundle.resolvingSymlinksInPath(),
                owner: getpid(),
                hadLibrary: hadLibrary,
                now: Date()
            )
        }
    }

    @discardableResult
    static func endWatchOnQuit(
        _ store: UpdateWayBack,
        center: NotificationCenter = .default,
        pid: Int32 = getpid(),
        state: @escaping @MainActor () -> MenuState?
    ) -> NSObjectProtocol {
        center.addObserver(
            forName: NSApplication.willTerminateNotification,
            object: nil,
            queue: nil
        ) { _ in
            MainActor.assumeIsolated {
                guard let state = state(),
                    UpdateWayBack.quitEndsWatch(
                        openFailure: state.openFailure,
                        keychainBlocked: state.keychainBlocked
                    )
                else { return }
                store.dismiss(pid: pid)
            }
        }
    }

    var code: Data? {
        guard case .kept(_, let code) = state else { return nil }
        return code
    }

    func wait(hadLibrary: Bool) -> UpdateWait? {
        switch state {
        case .kept(hadLibrary, _) where stillKept(): return nil
        case .saving: return .savingWayBack
        case .failed(let at) where abs(clock().timeIntervalSince(at)) < Self.retryAfter:
            return .noWayBack
        case .idle, .kept, .failed: break
        }
        state = .saving
        let save = save
        Task {
            let kept = await Task.detached(priority: .userInitiated) {
                try? save(hadLibrary)
            }.value
            state = kept.map { .kept(hadLibrary: hadLibrary, code: $0) } ?? .failed(clock())
            changed()
        }
        return .savingWayBack
    }
}
