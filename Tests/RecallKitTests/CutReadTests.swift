import Foundation
import RecallCore
import RecallScreen
import RecallStorage
import Testing

@testable import RecallKit

private struct Row: AccessibilityNode {
    var role: String? = "AXStaticText"
    var value: String?
    var rows: [Row] = []
    var subrole: String? { nil }
    var title: String? { nil }
    var label: String? { nil }
    var url: String? { nil }
    var document: String? { nil }
    var placeholder: String? { nil }
    var urlRead: AttributeRead { .missing }
    var documentRead: AttributeRead { .missing }
    var childrenRead: [Row]? { rows }
}

private func read(_ texts: [String], characters: Int = 50_000, nodes: Int = 4_000) -> String {
    var limits = TextWalkLimits.standard
    limits.maxCharacters = characters
    limits.maxNodes = nodes
    limits.maxDuration = .seconds(60)
    let window = Row(role: "AXGroup", rows: texts.map { Row(value: $0) })
    return TextWalker(limits: limits).collectText(from: window)
}

@Test(arguments: [10, 900])
func whatWasMaskedInOneReadNeverReturnsInPartFromTheNext(count: Int) throws {
    let filler = (0..<count).map { "entry \($0) in the ordinary log of today" }
    let element = "<password>correct horse battery staple</password>"
    let boxes = ["4111", "5222", "6333", "7447"]
    let window = filler + [element] + boxes + ["End"]
    let before = filler.map(\.count).reduce(0, +)
    let texts =
        [read(window)]
        + stride(from: 12, through: 60, by: 6).map { read(window, characters: before + $0) }
        + (1...6).map { read(window, nodes: 1 + count + $0) }
        + [read(["Newer"] + window), read(["Newer"] + window, nodes: 1 + count + 4)]
    let (pipeline, store) = try makePipeline(
        texts.enumerated().map { makeSnapshot($1, at: 1_800_000_000 + Double($0) * 2) }
    )
    for _ in texts { try pipeline.captureOnce() }
    let saved = try store.recentMoments(from: .distantPast, to: .distantFuture, limit: 100)
        .map(\.text)
    #expect(!saved.isEmpty)
    for text in saved {
        #expect(!text.contains("correct"))
        #expect(!text.contains("horse"))
        #expect(boxes.filter(text.contains).count < 2)
    }
}
