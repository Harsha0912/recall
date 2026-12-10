// Target: RecallKitTests (uses makePipeline/makeSnapshot from CapturePipelineTests.swift)
import Foundation
import RecallKit
import Testing

struct InterrogateMergePrefixTests {
    /// "Hi" scrolls away; the remaining line merely starts with "Hi".
    /// No line grew, so the old row must be kept and "Hi" stay searchable.
    @Test func lineThatVanishedIsNotTreatedAsGrownBecauseAnotherOldLineStartsWithIt() throws {
        let (pipeline, store) = try makePipeline([
            makeSnapshot("Hi\nHistory of Rome", at: 0),
            makeSnapshot("History of Rome", at: 2),
        ])

        try pipeline.captureOnce()
        let second = try pipeline.captureOnce()

        guard case .saved = second else {
            Issue.record("expected a new moment, got \(second)")
            return
        }
        #expect(try store.count() == 2)
        #expect(try store.search("Hi").count == 1)
    }
}
