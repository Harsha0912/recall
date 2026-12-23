import Foundation
import RecallCore
import os

struct SwitchStamp: Equatable {
    let file: FileStamp?
    let holdChanges: Int
}

public struct SwitchChanges: Sendable {
    let stamp: @Sendable () -> SwitchStamp?

    public static let none = SwitchChanges { nil }
}

public final class SavedPause: Sendable {
    private struct Seen {
        var stamp: SwitchStamp?
        var paused = true
        var microphoneIsOff = true
        var reported = false
    }

    private let control: RecordingControl
    private let seen = OSAllocatedUnfairLock(initialState: Seen())
    private let report = OSAllocatedUnfairLock<(@Sendable (RecordingState) -> Void)?>(
        initialState: nil
    )

    public init(control: RecordingControl) {
        self.control = control
    }

    public var changes: SwitchChanges {
        SwitchChanges { [control] in control.stamp() }
    }

    public func onPause(_ handler: @escaping @Sendable (RecordingState) -> Void) {
        report.withLock { $0 = handler }
    }

    public var isPaused: Bool {
        let (paused, began) = check()
        if let began { report.withLock { $0 }?(began) }
        return paused
    }

    public var isMicrophoneOff: Bool {
        let paused = isPaused
        return paused || seen.withLock { $0.microphoneIsOff }
    }

    private func check() -> (paused: Bool, began: RecordingState?) {
        seen.withLock { seen in
            let stamp = control.stamp()
            let isHeld = control.holdsUnsavedPause
            if !isHeld, stamp.file != nil, stamp == seen.stamp { return (seen.paused, nil) }
            var state = try? control.read()
            if isHeld, state?.paused != true { state = state?.held(until: nil) ?? .unreadable }
            seen.paused = state?.paused ?? true
            seen.microphoneIsOff = state?.microphoneEnabled != true
            let isSettled =
                state?.paused == false && stamp.file != .missing && control.stamp() == stamp
            seen.stamp = isSettled ? stamp : nil
            guard let state else { return (true, nil) }
            defer { seen.reported = state.paused }
            return (state.paused, state.paused && !seen.reported ? state : nil)
        }
    }
}
