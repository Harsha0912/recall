import Foundation

public final class ParentWatch: @unchecked Sendable {
    private let source: DispatchSourceProcess
    private let lock = NSLock()
    private var fired = false
    private let onGone: @Sendable () -> Void

    public init(
        parent: pid_t,
        queue: DispatchQueue = .global(qos: .utility),
        onGone: @escaping @Sendable () -> Void
    ) {
        self.onGone = onGone
        source = DispatchSource.makeProcessSource(
            identifier: parent,
            eventMask: .exit,
            queue: queue
        )
        source.setEventHandler { [weak self] in self?.fire() }
        source.resume()
        if parent <= 1 || (kill(parent, 0) != 0 && errno == ESRCH) {
            queue.async { [weak self] in self?.fire() }
        }
    }

    deinit {
        source.cancel()
    }

    private func fire() {
        let first = lock.withLock {
            defer { fired = true }
            return !fired
        }
        if first {
            onGone()
        }
    }
}
