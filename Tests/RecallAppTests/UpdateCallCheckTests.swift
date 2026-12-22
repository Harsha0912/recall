import Testing

@testable import RecallApp

@Suite struct UpdateCallCheckTests {
    private func onCall(_ bundleID: String, input: Bool, output: Bool) -> Bool {
        let sound = UpdateCallCheck.Sound(bundleID: bundleID, input: input, output: output)
        return UpdateCallCheck(sounds: { [sound] }).onCall
    }

    @Test(arguments: [
        "us.zoom.xos", "com.microsoft.teams2", "Cisco-Systems.Spark", "com.apple.FaceTime",
    ])
    func aCallAppCountsEvenWhenItsMicrophoneIsMuted(bundleID: String) {
        #expect(onCall(bundleID, input: true, output: true))
        #expect(onCall(bundleID, input: false, output: true))
        #expect(!onCall(bundleID, input: false, output: false))
    }

    @Test(arguments: [
        "com.google.Chrome.helper", "com.apple.WebKit.GPU", "org.mozilla.firefox",
        "company.thebrowser.browser.helper", "com.tinyspeck.slackmacgap.helper",
        "com.hnc.Discord.helper.Renderer",
    ])
    func aBrowserOrChatCountsOnlyWhileItUsesTheMicrophone(bundleID: String) {
        #expect(onCall(bundleID, input: true, output: false))
        #expect(!onCall(bundleID, input: false, output: true))
    }

    @Test func otherAppsThatKeepTheMicrophoneOpenNeverHoldAnUpdate() {
        #expect(!onCall("com.example.dictation", input: true, output: true))
        #expect(!UpdateCallCheck(sounds: { [] }).onCall)
    }

    @Test func aCallSaysWhatItWaitsFor() {
        #expect(UpdateWait.onCall.explanation == "Waiting for your call to end.")
        #expect(
            UpdateWait.decide(
                requested: true,
                holds: [],
                app: .onCall,
                idle: 999,
                interacting: false
            ) == .onCall
        )
    }
}
