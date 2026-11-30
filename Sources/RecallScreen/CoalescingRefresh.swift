actor CoalescingRefresh {
    private let work: @Sendable () async -> Void
    private var isRunning = false
    private var runAgain = false

    init(_ work: @escaping @Sendable () async -> Void) {
        self.work = work
    }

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
