import RecallAudio
import RecallCore
import Testing

@Test func newDefaultPasswordManagersAreLeftOutOfSystemAudio() {
    let running: [(processID: Int32, bundleID: String)] = [
        (1, "com.markmcguill.strongbox.mac"),
        (2, "com.keepassium.ios"),
        (3, "com.nordsec.nordpass"),
        (4, "com.sibersystems.RoboFormMac"),
        (5, "com.authy.authy-mac"),
        (6, "us.zoom.xos"),
    ]
    let excluded = SystemAudioExclusions.processIDs(
        running: running,
        silenced: ExclusionList.defaults.bundleIDs
    )
    #expect(excluded == [1, 2, 3, 4, 5])
}

@Test func aDefaultPasswordManagerRunningWithNoWindowSilencesSystemAudio() {
    let unlisted = SystemAudioExclusions.unlistedSilencedApps(
        running: ["com.nordsec.nordpass", "us.zoom.xos"],
        listed: ["us.zoom.xos"],
        silenced: ExclusionList.defaults.bundleIDs
    )
    #expect(unlisted == ["com.nordsec.nordpass"])
}
