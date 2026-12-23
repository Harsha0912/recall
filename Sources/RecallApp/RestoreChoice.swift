struct RestoreChoice: Equatable {
    private(set) var isWaiting = false
    private var isWelcomeOpen = true
    private(set) var isRestoring = false
    private var wasPaused = false

    var holdsStart: Bool { isWaiting || isRestoring }

    init(isWaiting: Bool = false) { self.isWaiting = isWaiting }

    mutating func welcomeClosed() -> Bool {
        isWelcomeOpen = false
        return finishIfReady()
    }

    mutating func resumes(isPaused: Bool) -> Bool {
        guard !isRestoring else { return false }
        defer { wasPaused = isPaused }
        return wasPaused && !isPaused && isWaiting && isWelcomeOpen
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
