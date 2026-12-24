import Foundation
import Testing

@testable import RecallApp

@Test func onlySomethingThatIsGoneIsCalledGone() {
    let gone = CocoaError(.fileNoSuchFile)
    #expect(OpeningProblem.moment.message(after: gone) == "This moment is no longer available.")
    #expect(OpeningProblem.frame.message(after: gone) == "This frame is no longer available.")
    for other: any Error in [
        CocoaError(.fileReadCorruptFile), URLError(.badServerResponse), CancellationError(),
    ] {
        #expect(OpeningProblem.moment.message(after: other) == "Recall couldn’t load this moment.")
        #expect(OpeningProblem.frame.message(after: other) == "Recall couldn’t load this frame.")
        #expect(OpeningProblem.audio(after: other) == OpeningProblem.audio)
    }
}

@Test(arguments: [URLError.Code.notConnectedToInternet, .timedOut, .cannotFindHost])
func aRecordingThatNeedsTheInternetSaysSo(code: URLError.Code) {
    let error = URLError(code)
    let start =
        " isn’t on this Mac, and Recall couldn’t reach Google Drive. Check your internet connection, "
        + "then "
    #expect(OpeningProblem.frame.message(after: error) == "This video\(start)open this again.")
    #expect(
        OpeningProblem.frame.message(after: error, next: .tryAgain)
            == "This video\(start)try again."
    )
    #expect(
        OpeningProblem.audio(after: error)
            == "This audio\(start)open this again. Your transcript is still here."
    )
    #expect(OpeningProblem.moment.message(after: error) == "Recall couldn’t load this moment.")
}
