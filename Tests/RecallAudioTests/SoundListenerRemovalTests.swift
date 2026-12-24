import Foundation
import RecallProcessTestSupport
import Testing
import os

@testable import RecallAudio

@Test(.enabled(if: CoreAudioOutputWatch.isAvailable), .timeLimit(.minutes(5)))
func aRestartedSoundWatchHearsEachChangeOnce() async throws {
    let restarted = CoreAudioOutputWatch()
    let steady = CoreAudioOutputWatch()
    let heard = OSAllocatedUnfairLock(initialState: (restarted: 0, steady: 0))
    for _ in 0..<5 {
        try #require(restarted.start { _ in })
        restarted.stop()
    }
    try #require(steady.start { if $0 == .list { heard.withLock { $0.steady += 1 } } })
    try #require(restarted.start { if $0 == .list { heard.withLock { $0.restarted += 1 } } })
    defer {
        restarted.stop()
        steady.stop()
    }
    let lateBefore = AudioPropertyListener.lateListCalls
    let visitor = Process()
    visitor.executableURL = URL(fileURLWithPath: "/usr/sbin/system_profiler")
    visitor.arguments = ["SPAudioDataType"]
    visitor.standardOutput = FileHandle.nullDevice
    try visitor.run()
    defer { if visitor.isRunning { visitor.terminate() } }
    try await waitUntil("both watches to hear the sound list change") {
        !visitor.isRunning && heard.withLock { $0.steady > 0 && $0.restarted > 0 }
    }
    try await Task.sleep(for: .seconds(1))
    let counts = heard.withLock { $0 }
    try #require(counts.steady > 0)
    #expect(counts.restarted > 0)
    #expect(counts.restarted <= counts.steady + 1)
    #expect(AudioPropertyListener.lateListCalls - lateBefore < 5)
}
