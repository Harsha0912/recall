import RecallKit
import Testing

@testable import RecallApp

@Test func requestingPermissionsOpensThePaneOfTheFirstOneMissing() async {
    #expect(await PermissionRequester.paneToOpen(stillMissing: []) == nil)
    let pane = await PermissionRequester.paneToOpen(stillMissing: [.screenRecording, .microphone])
    #expect(pane == .screenRecording)
}
