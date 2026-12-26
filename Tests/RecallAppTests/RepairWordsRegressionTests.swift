import Foundation
import Network
import RecallCore
import Testing

@testable import RecallApp
@testable import RecallKit
@testable import RecallServer

@Test(arguments: [DownloadLaunch.diskImage, .translocated])
func theReplaceStepsWarnAboutAPauseThatIsNotSaved(launch: DownloadLaunch) throws {
    let installed = URL(filePath: "/Applications/Recall.app", directoryHint: .notDirectory)
    let advice = DownloadAdvice.replace(installed)
    let text = advice.text(for: launch, home: "/made/up")
    let quit = try #require(text.range(of: "Quit Recall"))
    let drag = try #require(text.range(of: "2. Drag"))
    let warning = try #require(text.range(of: "“Pause Not Saved”"))

    #expect(quit.lowerBound < warning.lowerBound)
    #expect(warning.upperBound < drag.lowerBound)
}

@Test func theRepairStepsLeaveScreenVideoUnanswered() throws {
    let advice = ProblemAlert.advice(
        for: RecordingControlError(path: "/made/up/control.json", reason: "bad")
    )
    let start = try #require(advice.range(of: "holding only "))
    let end = try #require(advice.range(of: "}", range: start.upperBound..<advice.endIndex))
    let repair = Data(advice[start.upperBound..<end.upperBound].utf8)

    let state = try JSONDecoder().decode(RecordingState.self, from: repair)

    #expect(state.paused && !state.pauseIsUnknown)
    #expect(!state.visualRecordEnabled && state.videoIsUnknown)
}

@Test func aTakenPortIsNamedWithWhatToDo() {
    let advice = ProblemAlert.advice(
        for: ServerStartError(port: 4_040, underlying: .posix(.EADDRINUSE))
    )

    #expect(advice.contains("Port 4040"))
    #expect(advice.contains("already in use"))
}
