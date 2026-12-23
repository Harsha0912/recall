import AppKit
import ObjectiveC
import Testing

@testable import RecallApp

@MainActor
private final class Steps {
    var all: [String] = []
}

@MainActor
struct DeleteQuestionInFrontTests {
    private func replacing<Result>(
        _ selector: Selector,
        of type: AnyClass,
        with block: Any,
        _ work: () throws -> Result
    ) throws -> Result {
        let method = try #require(class_getInstanceMethod(type, selector))
        let replacement = imp_implementationWithBlock(block)
        let original = method_setImplementation(method, replacement)
        defer {
            method_setImplementation(method, original)
            imp_removeBlock(replacement)
        }
        return try work()
    }

    @Test func theDeleteQuestionComesInFrontOfTheOtherAppBeforeItAsks() throws {
        _ = NSApplication.shared
        let steps = Steps()
        let forward: @convention(block) (NSObject, Bool) -> Void = { _, overOthers in
            MainActor.assumeIsolated { if overOthers { steps.all.append("in front") } }
        }
        let politely: @convention(block) (NSObject) -> Void = { _ in }
        let question: @convention(block) (NSObject) -> Int = { _ in
            MainActor.assumeIsolated { steps.all.append("question") }
            return NSApplication.ModalResponse.alertFirstButtonReturn.rawValue
        }
        let deletes = try replacing(
            NSSelectorFromString("activateIgnoringOtherApps:"),
            of: NSApplication.self,
            with: forward
        ) {
            try replacing(
                NSSelectorFromString("activate"),
                of: NSApplication.self,
                with: politely
            ) {
                try replacing(#selector(NSAlert.runModal), of: NSAlert.self, with: question) {
                    DeleteDialogs.confirm(minutes: 5, isCurrent: { true })
                }
            }
        }
        #expect(!deletes)
        #expect(steps.all == ["in front", "question"])
    }
}
