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
