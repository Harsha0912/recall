import Testing

@testable import RecallApp

@MainActor @Test func contextPreviewStartsLoadingWithNothingToCopy() {
    let model = ContextPreviewModel()
    #expect(model.phase == .loading)
    #expect(model.note == nil)
    #expect(model.size == nil)
    #expect(!model.canCopy)
    #expect(model.copy() == nil)
    #expect(model.phase == .loading)
}

@MainActor @Test func contextPreviewCopiesTheReadyNoteOnce() {
    let model = ContextPreviewModel()
    model.show("Editing notes")
    #expect(model.phase == .ready("Editing notes"))
    #expect(model.size == "13 characters")
    #expect(model.canCopy)
    #expect(model.copy() == "Editing notes")
    #expect(!model.canCopy)
    #expect(model.phase == .copied("Editing notes"))
    #expect(model.note == "Editing notes")
    #expect(model.copy() == nil)
}

@MainActor @Test func contextPreviewCountsOneCharacter() {
    let model = ContextPreviewModel()
    model.show("A")
    #expect(model.size == "1 character")
}

@MainActor @Test func contextPreviewShowsTheFirstLineOfAFailure() {
    let model = ContextPreviewModel()
    model.fail("History is not open.\nMore detail")
    #expect(model.phase == .failed("History is not open."))
    #expect(model.note == nil)
    #expect(model.copy() == nil)
}

@MainActor @Test func contextPreviewNamesAnEmptyFailure() {
    let model = ContextPreviewModel()
    model.fail("")
    #expect(model.phase == .failed("Something went wrong."))
}

@MainActor @Test func contextPreviewKeepsTheFirstResult() {
    let model = ContextPreviewModel()
    model.show("First")
    model.fail("Late failure")
    model.show("Second")
    #expect(model.phase == .ready("First"))
}

@MainActor @Test func contextPreviewReturnsToTheAppItCameFrom() {
    func target(_ front: String?, earlier: String?) -> String? {
        ContextPreviewController.returnTarget(front: front, current: "Recall", earlier: earlier)
    }
    #expect(target("Notes", earlier: nil) == "Notes")
    #expect(target("Recall", earlier: "Notes") == "Notes")
    #expect(target("Mail", earlier: "Notes") == "Mail")
    #expect(target(nil, earlier: nil) == nil)
}
