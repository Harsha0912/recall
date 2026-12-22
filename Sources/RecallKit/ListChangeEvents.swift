import RecallCore
import os

final class ListChangeEvents: WindowEventWatch, Sendable {
    private struct Watching {
        var observer: LiveExclusions.Observer?
        var version: Int
    }

    private let windows: any WindowEventWatch
    private let list: LiveExclusions
    private let watching: OSAllocatedUnfairLock<Watching>

    init(_ windows: any WindowEventWatch, list: LiveExclusions) {
        self.windows = windows
        self.list = list
        watching = OSAllocatedUnfairLock(initialState: Watching(version: list.version))
    }

    func start(onEvent: @escaping @Sendable () -> Void) {
        replaceObserver(with: list.observe(onEvent))
        windows.start(onEvent: onEvent)
        let version = list.version
        let missedAChange = watching.withLock { watching in
            defer { watching.version = version }
            return watching.version != version
        }
        if missedAChange { onEvent() }
    }

    func stop() {
        replaceObserver(with: nil)
        windows.stop()
    }

    private func replaceObserver(with next: LiveExclusions.Observer?) {
        let old = watching.withLock { watching in
            defer { watching.observer = next }
            return watching.observer
        }
        if let old { list.stopObserving(old) }
    }
}
