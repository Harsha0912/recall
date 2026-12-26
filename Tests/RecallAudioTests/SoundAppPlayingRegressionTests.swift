import Foundation
import Testing

@testable import RecallAudio

private func program(
    _ processID: Int32,
    _ bundleID: String,
    parent: Int32 = 0,
    isPlaying: Bool = true
) -> AudioProcess {
    AudioProcess(
        objectID: UInt32(processID),
        processID: processID,
        parentProcessID: parent,
        bundleID: bundleID,
        isRunningOutput: isPlaying
    )
}

struct SoundAppPlayingRegressionTests {
    @Test func onlyTheCallsOwnAppCountsAsPlayingInACall() {
        let call = ListedApp(processID: 10, bundleID: "com.example.call")
        func plays(_ process: AudioProcess) -> Bool {
            StuckCaptureWatch.plays(call, in: [process])
        }
        #expect(plays(program(10, "com.example.call")))
        #expect(plays(program(30, "com.example.call.helper")))
        #expect(plays(program(31, "", parent: 10)))
        #expect(!plays(program(10, "com.example.call", isPlaying: false)))
        #expect(!plays(program(20, "com.example.player")))
        #expect(!plays(program(40, "com.example.callkit")))
    }

    @Test func nothingCountsAsPlayingOnceTheSoundListCannotBeRead() {
        let time = ContinuousClock.now
        var history = OutputHistory(watching: true)
        history.record(
            [program(10, "com.example.call")],
            startedAt: time,
            finishedAt: time,
            event: nil
        )
        #expect(history.playing.count == 1)
        history.record(nil, startedAt: time, finishedAt: time, event: nil)
        #expect(history.playing.isEmpty)
    }
}
