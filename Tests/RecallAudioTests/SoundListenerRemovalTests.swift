import Foundation
import Testing
import os

@testable import RecallAudio

@Test(.enabled(if: CoreAudioOutputWatch.isAvailable))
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
    let visitor = Process()
    visitor.executableURL = URL(fileURLWithPath: "/usr/sbin/system_profiler")
    visitor.arguments = ["SPAudioDataType"]
    visitor.standardOutput = FileHandle.nullDevice
    try visitor.run()
    for _ in 0..<100 where visitor.isRunning || heard.withLock({ $0.steady }) == 0 {
        try await Task.sleep(for: .milliseconds(100))
    }
    try await Task.sleep(for: .seconds(1))
    let counts = heard.withLock { $0 }
    try #require(counts.steady > 0)
    #expect(abs(counts.restarted - counts.steady) <= 1)
}
