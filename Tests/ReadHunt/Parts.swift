import Foundation
import RecallCore

@testable import RecallKit
@testable import RecallScreen
@testable import RecallStorage

struct MadeNode: AccessibilityNode {
    var role: String?
    var value: String?
    var childrenRead: [MadeNode]?
    var subrole: String? { nil }
    var title: String? { nil }
    var label: String? { nil }
    var url: String? { nil }
    var document: String? { nil }
    var placeholder: String? { nil }
    var urlRead: AttributeRead { .missing }
    var documentRead: AttributeRead { .missing }
}

final class MadeFeed: ScreenSnapshotProvider {
    var current: ScreenSnapshot?
    func snapshot() throws -> ScreenSnapshot? { current }
}

enum Parts {
    static let kinds = ["document-middle", "document-end", "terminal", "chat", "still"]

    static func lines(_ count: Int, _ perLine: Int) -> [String] {
        var words = Words()
        return (0..<count).map { _ in words.sentence(perLine) }
    }

    static func windows(_ kind: String, steps: Int) -> [MadeNode] {
        var all = lines(kind == "terminal" ? 600 : 3_000, 12)
        var extra = Words(state: 77)
        return (0..<steps).map { step in
            switch kind {
            case "document-middle": all[2] = "word\(step) " + all[2]
            case "document-end": all[2] += " word\(step)"
            case "terminal": all += [extra.sentence(9), extra.sentence(9)]
            case "chat": all[1] += " word\(step)"
            default: break
            }
            if kind == "chat" {
                let rows = all.map { MadeNode(role: "AXStaticText", value: $0, childrenRead: []) }
                return MadeNode(role: "AXWindow", value: nil, childrenRead: rows)
            }
            let bridged = NSMutableString(string: all.joined(separator: "\n"))
            let area = MadeNode(role: "AXTextArea", value: bridged as String, childrenRead: [])
            return MadeNode(role: "AXWindow", value: nil, childrenRead: [area])
        }
    }

    static func snapshot(_ text: String, _ step: Int) -> ScreenSnapshot {
        ScreenSnapshot(
            appName: "Stage", bundleID: "test.example.stage", windowTitle: "Window", text: text,
            capturedAt: Date(timeIntervalSince1970: 1_800_000_000 + Double(step) * 2)
        )
    }

    static func time(_ name: String, _ count: Int, _ body: (Int) throws -> Void) rethrows {
        var each: [Double] = []
        for index in 1..<count {
            let start = threadCPU()
            try body(index)
            each.append(threadCPU() - start)
        }
        say("part \(name): ms \(spread(each, 2))")
    }

    static func run(_ kind: String, steps: Int = 40) throws {
        let windows = windows(kind, steps: steps)
        let walker = TextWalker()
        let shots = windows.enumerated().map { snapshot(walker.collectText(from: $0.element), $0.offset) }
        let redactor = Redactor()
        try time("\(kind) walk", steps) { _ = walker.collectText(from: windows[$0]) }
        try time("\(kind) fingerprint", steps) { _ = ChangeDetector.fingerprint(of: shots[$0]) }
        try time("\(kind) mask", steps) { _ = redactor.redactCollectingSecrets(shots[$0].text) }
        try time("\(kind) mask_escapes", steps) { _ = redactor.redactEscapes(redacted: shots[$0].text) }
        try time("\(kind) merge_kind", steps) {
            let old = shots[$0 - 1]
            _ = MomentMerge.kind(lastSaved: old, lastSavedAt: old.capturedAt, next: shots[$0])
        }
        try time("\(kind) merge_carry", steps) {
            _ = MomentMerge.carry(shots[$0 - 1].text, into: shots[$0].text, except: shots[$0 - 1].text)
        }
        let folder = try scratch("parts")
        defer { try? FileManager.default.removeItem(at: folder) }
        let database = try RecallDatabase.open(in: folder, keyStore: InMemoryKeyStore())
        let feed = MadeFeed()
        let pipeline = CapturePipeline(
            provider: feed, store: database.moments, exclusions: .defaults, shortestUpdateGap: 30
        )
        feed.current = shots[0]
        _ = try pipeline.captureOnce()
        let before = Usage.of()
        var outcomes: [String: Int] = [:]
        try time("\(kind) pipeline", steps) {
            feed.current = shots[$0]
            let name = String(describing: try pipeline.captureOnce()).prefix { $0 != "(" }
            outcomes[String(name), default: 0] += 1
        }
        let wrote = Usage.of().logicalWrites - before.logicalWrites
        say("part \(kind) outcomes \(outcomes) chars \(shots[0].text.count) wrote_MB \(f(wrote, 2))")
    }

    static func loop(_ kind: String, seconds: Double) throws {
        let end = Date().addingTimeInterval(seconds)
        while Date() < end { try run(kind) }
    }
}
