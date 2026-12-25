import RecallKit
import Testing

@testable import RecallApp

@MainActor
@Test(arguments: [PermissionState.denied, .granted])
func requestingPermissionsOpensThePaneOfTheFirstOneMissing(state: PermissionState) async {
    var guided: [Permission] = []
    let missing = await PermissionRequester.requestMissing(
        permissions: [.accessibility, .screenRecording],
        check: {
            PermissionReport(accessibility: state, screenRecording: state, microphone: .granted)
        },
        ask: { _ in Issue.record("Nothing here is asked for") },
        openSettings: { _ in Issue.record("The guide opens the pane") },
        guide: { guided.append($0) }
    )
    let expected: [Permission] = state == .granted ? [] : [.accessibility, .screenRecording]
    #expect(missing == expected)
    #expect(guided == Array(expected.prefix(1)))
}
