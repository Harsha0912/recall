import Foundation

package final class RequestActivity: @unchecked Sendable {
    private let lock = NSLock()
    private var open = 0

    package init() {}

    package var isBusy: Bool { lock.withLock { open > 0 } }

    package var count: Int { lock.withLock { open } }

    package func begin() -> Hold {
        lock.withLock { open += 1 }
        return Hold(self)
    }

    private func finish() {
        lock.withLock { open -= 1 }
    }

    package final class Hold: @unchecked Sendable {
        private let lock = NSLock()
        private var activity: RequestActivity?

        fileprivate init(_ activity: RequestActivity) {
            self.activity = activity
        }

        deinit {
            end()
        }

        package func end() {
            let ending: RequestActivity? = lock.withLock {
                let current = activity
                activity = nil
                return current
            }
            ending?.finish()
        }
    }
}
