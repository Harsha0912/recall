public final class LongWindow {
    private static let fullCheck: Duration = .seconds(10)
    private static let longestReuse: Duration = .seconds(30)

    private var window: IdleTextReuse.Window?
    private var leftOut: Int?
    private var checkedAt: ContinuousClock.Instant?
    private var askAgainAt: ContinuousClock.Instant?
    private(set) var tookNewest = false
    private var lastShown: (text: String, at: ContinuousClock.Instant)?
    var hasLastShown: Bool { lastShown != nil }

    public init() {}

    func look(at window: IdleTextReuse.Window) {
        if self.window != window {
            reset()
        }
        self.window = window
    }

    func reset() {
        forget()
        askAgainAt = nil
        tookNewest = false
        lastShown = nil
    }

    func finish(
        _ text: String,
        tookNewest: Bool,
        couldNotShow: Bool,
        at now: ContinuousClock.Instant
    ) -> String {
        if couldNotShow, let last = lastShown, now < last.at + Self.longestReuse {
            return last.text
        }
        self.tookNewest = tookNewest
        lastShown = tookNewest && window?.place != nil ? (text, now) : nil
        return text
    }

    func isExpected(at now: ContinuousClock.Instant) -> Bool {
        checkedAt.map { now < $0 + Self.fullCheck } ?? false
    }

    func mayAnswer(at now: ContinuousClock.Instant) -> Bool {
        askAgainAt.map { now >= $0 } ?? true
    }

    func cannotAnswer(at now: ContinuousClock.Instant) {
        forget()
        askAgainAt = now + Self.fullCheck
    }

    func stillLong(leftOut: Int) -> Bool {
        guard let before = self.leftOut else { return false }
        return leftOut * 10 >= before * 9
    }

    func remember(leftOut: Int, at now: ContinuousClock.Instant) {
        self.leftOut = leftOut
        checkedAt = now
    }

    func forget() {
        leftOut = nil
        checkedAt = nil
    }
}
