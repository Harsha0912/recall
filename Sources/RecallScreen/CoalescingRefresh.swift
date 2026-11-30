/// Runs a refresh one at a time. A request that comes while one runs asks
/// for one more run right after it, so the newest state always lands last.
///
/// Without this, two refreshes (the two-second timer and an app launch)
/// could run at once, and the older window list could finish second and
/// put back a private window that was just left out.
actor CoalescingRefresh {
    private let work: @Sendable () async -> Void
    private var isRunning = false
    private var runAgain = false

    init(_ work: @escaping @Sendable () async -> Void) {
        self.work = work
    }

    /// Runs the work now, or once more after the run in progress. Returns
    /// when the work it asked for is done or handed to the run in progress.
    func request() async {
        guard !isRunning else {
            runAgain = true
            return
        }
        isRunning = true
        repeat {
            runAgain = false
            await work()
        } while runAgain
        isRunning = false
    }
}
