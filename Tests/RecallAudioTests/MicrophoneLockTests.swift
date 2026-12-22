import Foundation
import Testing

@testable import RecallAudio

@Test func aMicrophoneStuckOpeningDoesNotBlockADiscardOrItsStatus() async throws {
    let input = MicrophoneInput(isAway: { false })
    let opened = DispatchSemaphore(value: 0)
    let release = DispatchSemaphore(value: 0)
    let opening = Thread {
        input.lock.withLock {
            opened.signal()
            release.wait()
        }
    }
    opening.start()
    defer { release.signal() }
    let answered = await withCheckedContinuation { continuation in
        DispatchQueue(label: "recall.test.microphone").async {
            opened.wait()
            let done = DispatchSemaphore(value: 0)
            Thread {
                input.discardHeld()
                _ = input.savingNothing()
                done.signal()
            }.start()
            continuation.resume(returning: done.wait(timeout: .now() + 20) == .success)
        }
    }
    #expect(answered)
}
