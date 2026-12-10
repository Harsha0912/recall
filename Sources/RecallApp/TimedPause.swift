import Foundation

/// "Pause for 15 minutes": remembers when recording should start again.
///
/// It compares wall clock times, so a Mac that sleeps through the end of
/// the pause resumes on the first check after it wakes. It lives only in
/// the app's memory. If Recall quits during a timed pause, it starts paused
/// next time, because recording when you did not expect it is worse than
/// a gap.
struct TimedPause: Equatable {
    private(set) var resumeAt: Date?

    mutating func start(minutes: Int, now: Date) {
        resumeAt = now.addingTimeInterval(Double(minutes) * 60)
    }

    mutating func cancel() {
        resumeAt = nil
    }

    /// True once the pause has run its time.
    func isDue(now: Date) -> Bool {
        guard let resumeAt else { return false }
        return now >= resumeAt
    }
}
