import AppKit
import Foundation
import RecallCore
import Testing

@testable import RecallAudio

/// The app stops every source before sleep and starts it again on wake.
/// The microphone must come back after that, every time.
@Test func theMicrophoneRecordsAgainAfterSleepAndWake() async throws {
    let context = try makeTestContext()
    let mic = FakeAudioInput()
    let handler = CollectingHandler()
    let recorder = AudioRecorder(
        context: context,
        chunkHandler: handler,
        inputs: [.mic: mic],
        options: AudioRecorderOptions(streams: [.mic]),
        timing: .fast,
        workFolder: context.dataDirectory.appendingPathComponent("work"),
        watchesSleep: true
    )
    try await recorder.start()
    #expect(mic.isRunning)

    // What macOS and the app do around sleep, in that order.
    let center = NSWorkspace.shared.notificationCenter
    center.post(name: NSWorkspace.willSleepNotification, object: nil)
    await recorder.stop()
    center.post(name: NSWorkspace.didWakeNotification, object: nil)
    await recorder.apply(RecordingState())
    try await recorder.start()
    // Gives a late sleep notice from before the stop time to arrive.
    try await Task.sleep(for: .milliseconds(200))

    #expect(mic.isRunning)
    #expect(await recorder.statusLine() == "mic recording, 0 clips saved")
    mic.push(TestAudio.syllables(seconds: 31), startingAt: Date())
    #expect(await eventually { handler.chunks.count == 1 })
    await recorder.stop()
}
