import Testing
import os

@testable import RecallAudio

@Test func theMicrophoneNeverAllowsASaveWhileThePauseIsSaved() throws {
    let paused = OSAllocatedUnfairLock(initialState: false)
    let input = MicrophoneInput(
        isAway: { false },
        isPaused: { paused.withLock { $0 } }
    )
    let permission = input.savePermission(generation: 0)
    #expect(permission.allows())

    paused.withLock { $0 = true }
    #expect(!permission.allows())
    #expect(throws: CancellationError.self) { try permission.check() }

    paused.withLock { $0 = false }
    #expect(permission.allows())
}
