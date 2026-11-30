import RecallAudio
import Testing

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

@Test func anExcludedAppWithNoWindowSilencesSystemAudio() {
    let unlisted = SystemAudioExclusions.unlistedSilencedApps(
        running: ["com.spotify.client", "com.google.Chrome.helper", "us.zoom.xos"],
        listed: ["us.zoom.xos"],
        silenced: ["com.spotify.client", "com.google.Chrome"]
    )
    #expect(unlisted == ["com.spotify.client"])

    let none = SystemAudioExclusions.unlistedSilencedApps(
        running: ["com.spotify.client"],
        listed: ["com.spotify.client"],
        silenced: ["com.spotify.client"]
    )
    #expect(none.isEmpty)
}
