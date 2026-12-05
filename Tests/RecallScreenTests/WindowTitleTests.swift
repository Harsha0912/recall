import ApplicationServices
import Testing

@testable import RecallScreen

@Test func usesTheWindowTitleWhenTheAppAnswers() {
    #expect(AccessibilityReader.windowTitle(from: .value("Docs")) == "Docs")
}

@Test func usesAnEmptyTitleForAWindowWithoutOne() {
    #expect(AccessibilityReader.windowTitle(from: .missing) == "")
}

@Test func readsNothingWhenTheTitleReadFails() {
    // A private window whose app did not answer in time must not be read.
    #expect(AccessibilityReader.windowTitle(from: .failed) == nil)
}

@Test func timeoutsAndOtherErrorsCountAsFailed() {
    #expect(AttributeRead(error: .cannotComplete) == .failed)
    #expect(AttributeRead(error: .invalidUIElement) == .failed)
    #expect(AttributeRead(error: .apiDisabled) == .failed)
}

@Test func noValueCountsAsMissing() {
    #expect(AttributeRead(error: .noValue) == .missing)
    #expect(AttributeRead(error: .attributeUnsupported) == .missing)
}
