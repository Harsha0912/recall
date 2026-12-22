import Foundation

enum UpdateChoice: Equatable, Sendable {
    case install
    case dismiss
    case skip
}

@MainActor
final class UpdateChoiceRelay {
    private var reply: ((UpdateChoice) -> Void)?

    init(_ reply: @escaping (UpdateChoice) -> Void) {
        self.reply = reply
    }

    var isWaiting: Bool { reply != nil }

    func send(_ choice: UpdateChoice) {
        let reply = reply
        self.reply = nil
        reply?(choice)
    }
}

@MainActor
protocol UpdateNowOwner: AnyObject {
    func updateNowFound(_ offer: UpdateOffer) -> UpdateOffer.Decision
    func updateNowEnded(_ result: UpdateNowResult)
    func updateNowFailed(_ reason: String)
    func updateNowCanRetry(_ retry: @escaping () -> Void)
    func updateNowSessionClosed()
    func relaunchFailed()
}

@MainActor
protocol StandardUpdateWindows: AnyObject {
    func showUpdateInFocus()
    func dismissUpdateInstallation()
}

@MainActor
final class UpdateNowRouter {
    enum Mode: Equatable, Sendable {
        case idle
        case express
        case installing
        case stopping
    }

    enum Route: Equatable, Sendable {
        case standard
        case handled
    }

    private enum Pending {
        case found(UpdateOffer, UpdateChoiceRelay)
        case ready(UpdateChoiceRelay)
    }

    weak var owner: (any UpdateNowOwner)?
    private let windows: any StandardUpdateWindows
    private(set) var mode = Mode.idle
    private var cancellation: (() -> Void)?
    private var pending: Pending?

    init(windows: any StandardUpdateWindows) {
        self.windows = windows
    }

    var isIntercepting: Bool { mode != .idle }

    func begin(canCheck: Bool, check: () -> Void) -> Bool {
        guard let owner, mode == .idle else { return false }
        switch pending {
        case .found(let offer, let relay)?:
            guard relay.isWaiting else { return false }
            pending = nil
            mode = .express
            switch owner.updateNowFound(offer) {
            case .install:
                mode = offer.installing ? .installing : .express
                windows.dismissUpdateInstallation()
                relay.send(.install)
            case .attend:
                mode = .idle
                pending = .found(offer, relay)
                windows.showUpdateInFocus()
            case .lowSpace, .unknownSpace, .decline:
                mode = .idle
                pending = .found(offer, relay)
            }
            return true
        case .ready(let relay)?:
            guard relay.isWaiting else { return false }
            pending = nil
            mode = .installing
            windows.dismissUpdateInstallation()
            relay.send(.install)
            return true
        case nil:
            guard canCheck else { return false }
            mode = .express
            check()
            return true
        }
    }

    func cancel() {
        guard mode == .express else { return }
        mode = .stopping
        let cancellation = cancellation
        self.cancellation = nil
        cancellation?()
    }

    func checking(cancellation: @escaping () -> Void) -> Route {
        switch mode {
        case .idle: return .standard
        case .express, .installing:
            self.cancellation = cancellation
        case .stopping:
            cancellation()
        }
        return .handled
    }

    func found(
        _ offer: UpdateOffer,
        userInitiated: Bool,
        reply: @escaping (UpdateChoice) -> Void
    ) -> (Route, UpdateChoiceRelay) {
        let relay = UpdateChoiceRelay(reply)
        switch mode {
        case .stopping:
            relay.send(.dismiss)
            return (.handled, relay)
        case .express where userInitiated:
            cancellation = nil
            guard let owner else {
                mode = .idle
                pending = .found(offer, relay)
                return (.standard, relay)
            }
            switch owner.updateNowFound(offer) {
            case .install:
                if offer.installing { mode = .installing }
                relay.send(.install)
                return (.handled, relay)
            case .attend:
                mode = .idle
                pending = .found(offer, relay)
                return (.standard, relay)
            case .lowSpace, .unknownSpace, .decline:
                mode = .idle
                relay.send(.dismiss)
                return (.handled, relay)
            }
        case .express, .installing:
            end(.busy)
            pending = .found(offer, relay)
            return (.standard, relay)
        case .idle:
            pending = .found(offer, relay)
            return (.standard, relay)
        }
    }

    func downloading(cancellation: @escaping () -> Void) -> Route {
        switch mode {
        case .idle: return .standard
        case .express, .installing:
            self.cancellation = cancellation
        case .stopping:
            cancellation()
        }
        return .handled
    }

    func extracting() -> Route {
        guard mode != .idle else { return .standard }
        cancellation = nil
        return .handled
    }

    func progress() -> Route {
        mode == .idle ? .standard : .handled
    }

    func ready(reply: @escaping (UpdateChoice) -> Void) -> (Route, UpdateChoiceRelay) {
        let relay = UpdateChoiceRelay(reply)
        cancellation = nil
        switch mode {
        case .idle:
            pending = .ready(relay)
            return (.standard, relay)
        case .stopping:
            relay.send(.skip)
        case .express, .installing:
            mode = .installing
            relay.send(.install)
        }
        return (.handled, relay)
    }

    func installing(terminated: Bool, retry: @escaping () -> Void) -> Route {
        switch mode {
        case .idle: return .standard
        case .express, .installing:
            mode = .installing
            if !terminated { owner?.updateNowCanRetry(retry) }
        case .stopping:
            break
        }
        return .handled
    }

    func installed() -> Route {
        mode == .idle ? .standard : .handled
    }

    func notFound(_ result: UpdateNowResult) -> Route {
        switch mode {
        case .idle: return .standard
        case .express: end(result)
        case .installing, .stopping: break
        }
        return .handled
    }

    func failed(_ message: String) -> Route {
        switch mode {
        case .idle:
            owner?.relaunchFailed()
            return .standard
        case .express: end(.stopped(message))
        case .installing:
            mode = .idle
            cancellation = nil
            owner?.updateNowFailed(message)
        case .stopping: break
        }
        return .handled
    }

    func focus() -> Route {
        mode == .idle ? .standard : .handled
    }

    func dismissed() {
        pending = nil
        switch mode {
        case .express: end(.stopped("The update ended before it finished."))
        case .installing:
            mode = .idle
            cancellation = nil
            owner?.updateNowFailed("The update didn’t finish installing.")
        case .stopping:
            mode = .idle
            cancellation = nil
            owner?.updateNowSessionClosed()
        case .idle:
            cancellation = nil
        }
    }

    private func end(_ result: UpdateNowResult) {
        mode = .idle
        cancellation = nil
        owner?.updateNowEnded(result)
    }
}
