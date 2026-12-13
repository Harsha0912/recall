import Foundation

public final class IdleTextReuse {
    public struct Window: Equatable {
        public var bundleID: String
        public var title: String
        public var place: WindowPlace?
        public var url: String?

        public init(bundleID: String, title: String, place: WindowPlace?, url: String?) {
            self.bundleID = bundleID
            self.title = title
            self.place = place
            self.url = url
        }
    }

    public static let longestReuse: TimeInterval = 60

    private let secondsSinceInput: () -> TimeInterval
    private let now: () -> Date
    private var last: (window: Window, text: String, walkedAt: Date)?

    public init(
        secondsSinceInput: @escaping () -> TimeInterval = { UserInput.secondsSinceLast() },
        now: @escaping () -> Date = { Date() }
    ) {
        self.secondsSinceInput = secondsSinceInput
        self.now = now
    }

    public func text(in window: Window, walk: () -> TextWalker.Walk) -> String {
        let time = now()
        if let last, last.window == window, window.place != nil {
            let sinceWalk = time.timeIntervalSince(last.walkedAt)
            let idle = secondsSinceInput()
            if sinceWalk >= 0, sinceWalk < Self.longestReuse, idle >= UserInput.restAfter,
                idle > sinceWalk
            {
                return last.text
            }
        }
        let walked = walk()
        last = nil
        if window.place != nil, !walked.text.isEmpty, !walked.stoppedEarly {
            last = (window, walked.text, time)
        }
        return walked.text
    }

    public func forget() {
        last = nil
    }
}
