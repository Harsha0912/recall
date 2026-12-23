import Foundation
import Testing

@testable import RecallApp

@Test func onlySomethingThatIsGoneIsCalledGone() {
    let gone = CocoaError(.fileNoSuchFile)
    #expect(OpeningProblem.moment.message(after: gone) == "This moment is no longer available.")
    #expect(OpeningProblem.frame.message(after: gone) == "This frame is no longer available.")
    for other: any Error in [
        CocoaError(.fileReadCorruptFile), URLError(.notConnectedToInternet), CancellationError(),
    ] {
        #expect(OpeningProblem.moment.message(after: other) == "Recall couldn’t load this moment.")
        #expect(OpeningProblem.frame.message(after: other) == "Recall couldn’t load this frame.")
    }
}
