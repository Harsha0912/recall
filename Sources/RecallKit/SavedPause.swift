import Foundation
import RecallCore
import os

public struct SwitchChanges: Sendable {
    let stamp: @Sendable () -> FileStamp?

    public static let none = SwitchChanges { nil }
}

public final class SavedPause: Sendable {
    private struct Seen {
        var stamp: FileStamp?
        var paused = true
    }

    private let control: RecordingControl
    private let seen = OSAllocatedUnfairLock(initialState: Seen())

    public init(control: RecordingControl) {
        self.control = control
    }

    public var changes: SwitchChanges {
        SwitchChanges { [control] in control.fileStamp() }
    }

    public var isPaused: Bool {
        seen.withLock { seen in
            let stamp = control.fileStamp()
            if let stamp, stamp == seen.stamp { return seen.paused }
            let state = try? control.read()
            seen.paused = state?.paused ?? true
            let isSettled =
                state?.paused == false && stamp != .missing && control.fileStamp() == stamp
            seen.stamp = isSettled ? stamp : nil
            return seen.paused
        }
    }
}
