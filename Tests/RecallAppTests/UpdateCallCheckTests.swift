import RecallScreen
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
        "com.hnc.Discord.helper.Renderer", "com.tdesktop.Telegram",
        "org.telegram.desktop", "org.mozilla.plugincontainer",
    ])
    func aBrowserOrChatCountsOnlyWhileItUsesTheMicrophone(bundleID: String) {
        #expect(onCall(bundleID, input: true, output: false))
        #expect(!onCall(bundleID, input: false, output: true))
    }

    @Test func everyBrowserRecallKnowsCounts() {
        for bundleID in BrowserURLReader.browserBundleIDs {
            #expect(onCall(bundleID, input: true, output: false))
            #expect(onCall(bundleID + ".helper", input: true, output: false))
        }
    }

    private func wait(
        callMode: Bool = false,
        onCall: Bool = true,
        savingCall: Bool = false,
        backupRemoval: Bool = false,
        libraryOpen: Bool = true,
        libraryFailed: Bool = false
    ) -> UpdateWait? {
        let sounds = [
            UpdateCallCheck.Sound(bundleID: "us.zoom.xos", input: onCall, output: onCall)
        ]
        return UpdateWait.app(
            callMode: callMode,
            onCall: UpdateCallCheck(sounds: { sounds }).onCall,
            savingCall: savingCall,
            backupRemoval: backupRemoval,
            libraryOpen: libraryOpen,
            libraryFailed: libraryFailed,
            workIdle: true
        )
    }

    @Test func aCallHoldsTheUpdateWhateverStateTheLibraryIsIn() {
        #expect(wait() == .onCall)
        #expect(wait(libraryOpen: false, libraryFailed: true) == .onCall)
        #expect(wait(libraryOpen: false) == .onCall)
        #expect(wait(backupRemoval: true) == .onCall)
        #expect(wait(callMode: true) == .inCall)
        #expect(wait(onCall: false) == nil)
        #expect(wait(onCall: false, libraryOpen: false, libraryFailed: true) == .startupFailed)
        #expect(wait(onCall: false, libraryOpen: false) == .busy)
        #expect(wait(onCall: false, backupRemoval: true) == .backupRemoval)
    }

    @Test func theLastWordsOfACallHoldTheUpdateWhateverStateTheLibraryIsIn() {
        let saving = UpdateWait.held(.recording)
        #expect(wait(savingCall: true) == .onCall)
        #expect(wait(onCall: false, savingCall: true) == saving)
        #expect(wait(onCall: false, savingCall: true, backupRemoval: true) == saving)
        #expect(wait(onCall: false, savingCall: true, libraryOpen: false) == saving)
        #expect(
            wait(onCall: false, savingCall: true, libraryOpen: false, libraryFailed: true)
                == saving
        )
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
