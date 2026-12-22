struct RestoreChoice: Equatable {
    private(set) var isWaiting = false
    private var isWelcomeOpen = true
    private(set) var isRestoring = false

    init(isWaiting: Bool = false) { self.isWaiting = isWaiting }

    mutating func welcomeClosed() -> Bool {
        isWelcomeOpen = false
        return finishIfReady()
    }

    mutating func restoreOpened() { isRestoring = true }

    mutating func restoreClosed() -> Bool {
        isRestoring = false
        return finishIfReady()
    }

    mutating func historyIsBack() {
        isWaiting = false
        isRestoring = false
    }

    private mutating func finishIfReady() -> Bool {
        guard isWaiting, !isWelcomeOpen, !isRestoring else { return false }
        isWaiting = false
        return true
    }
}
