import Testing

@testable import RecallCLI

@Test func statusSaysWhetherPrivateWindowsAreRecordedAndHowToChangeIt() {
    #expect(
        PrivateWindowsLine.text(configured: false)
            == "Private windows: left out (the default; set \"recordPrivateWindows\": true in "
            + "config.json to record them)"
    )
    #expect(
        PrivateWindowsLine.text(configured: true)
            == "Private windows: recorded (\"recordPrivateWindows\": true in config.json)"
    )
}

@Test func statusSaysWhenTheRunningAppHasNotPickedUpTheSettingYet() {
    #expect(PrivateWindowsLine.mismatch(configured: true, running: true) == nil)
    #expect(PrivateWindowsLine.mismatch(configured: true, running: nil) == nil)
    #expect(PrivateWindowsLine.mismatch(configured: nil, running: false) == nil)
    #expect(
        PrivateWindowsLine.mismatch(configured: true, running: false)
            == "Private windows: the running app still has them left out. "
            + "To apply config.json, look at the Recall menu. "
            + "Unless it says Pause Not Saved, quit and reopen Recall."
    )
}
