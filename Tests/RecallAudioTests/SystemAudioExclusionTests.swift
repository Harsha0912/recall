import RecallAudio
import Testing

/// An app on the exclusion list is left out of system audio, with its
/// helper processes, which is where browsers and Electron apps play sound.
@Test func systemAudioLeavesOutSilencedAppsAndTheirHelpers() {
    let running: [(processID: Int32, bundleID: String)] = [
        (1, "com.apple.QuickTimePlayerX"),
        (2, "com.example.Telehealth"),
        (3, "com.example.telehealth.helper"),
        (4, "com.example.TelehealthOther"),
        (5, ""),
        (6, "us.zoom.xos"),
    ]

    let excluded = SystemAudioExclusions.processIDs(
        running: running,
        silenced: ["com.example.telehealth"]
    )

    #expect(excluded == [2, 3])
    #expect(SystemAudioExclusions.processIDs(running: running, silenced: []).isEmpty)
}
