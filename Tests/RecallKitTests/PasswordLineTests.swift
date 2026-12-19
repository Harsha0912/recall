import Foundation
import RecallKit
import RecallStorage
import Testing

private let sample = ["paper", "Moss", "Pebble"].joined()

@Test(arguments: ["short", "shortened", "extended", "renamed", "spacing"])
func anEditedPasswordLineStaysMaskedWhenItsLabelLeaves(scenario: String) throws {
    let short = String(sample.prefix(6))
    let partial = String(sample.prefix(10))
    let before: String
    let after: String
    switch scenario {
    case "short": (before, after) = (short, short)
    case "shortened": (before, after) = (sample, partial)
    case "extended": (before, after) = (partial, sample)
    case "renamed": (before, after) = (sample, sample)
    default: (before, after) = (partial + "\u{200B}" + sample.dropFirst(10), sample)
    }
    let folder = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
    defer { try? FileManager.default.removeItem(at: folder) }
    let db = try RecallDatabase.open(in: folder, keyStore: InMemoryKeyStore())
    let title = scenario == "renamed" ? "New title" : "Draft"
    let snapshots = [
        makeSnapshot("Account\npassword：\(before)\nRegion", title: "Draft"),
        makeSnapshot("\(after)\nRegion\nSave", title: title, at: 1_800_000_010),
        makeSnapshot("\(after)\nRegion\nCancel", title: title, at: 1_800_000_020),
    ]
    let capture = CapturePipeline(
        provider: FakeSnapshotProvider(snapshots),
        store: db.moments,
        exclusions: .defaults
    )
    for _ in snapshots {
        let result = try #require(savedText(try capture.captureOnce()))
        #expect(!result.contains(short))
        #expect(result.contains("[REDACTED:password]"))
    }
    let rows = try db.moments.search("region")
    #expect(!rows.isEmpty)
    #expect(rows.allSatisfy { !$0.moment.text.contains(short) && !$0.snippet.contains(short) })
}

@Test(arguments: ["app", "address", "reset", "different", "phrase"])
func keepingPasswordsMaskedLeavesUnrelatedTextAlone(scenario: String) throws {
    let folder = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
    defer { try? FileManager.default.removeItem(at: folder) }
    let db = try RecallDatabase.open(in: folder, keyStore: InMemoryKeyStore())
    let after: String
    switch scenario {
    case "different": after = String(sample.prefix(8)) + "different"
    case "phrase": after = "paperwork is ready"
    default: after = sample
    }
    let old = scenario == "phrase" ? "paper" : sample
    let capture = CapturePipeline(
        provider: FakeSnapshotProvider([
            makeSnapshot("password: \(old)\nRegion", url: "https://example.com/a"),
            makeSnapshot(
                "\(after)\nRegion\nこんにちは",
                bundleID: scenario == "app" ? "org.example.editor" : "com.apple.Notes",
                url: scenario == "address" ? "https://example.com/b" : "https://example.com/a",
                at: 1_800_000_005
            ),
        ]),
        store: db.moments,
        exclusions: .defaults
    )
    _ = try capture.captureOnce()
    if scenario == "reset" { capture.forgetLastSaved() }
    let result = try #require(savedText(try capture.captureOnce()))
    #expect(result.contains(after))
    #expect(result.contains("こんにちは"))
}

@Test(arguments: ["test", "word", "pass"])
func aShortPasswordDoesNotRewriteLargerWordsOrMasks(value: String) throws {
    let folder = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
    defer { try? FileManager.default.removeItem(at: folder) }
    let db = try RecallDatabase.open(in: folder, keyStore: InMemoryKeyStore())
    let capture = CapturePipeline(
        provider: FakeSnapshotProvider([
            makeSnapshot("password: \(value) \nForm"),
            makeSnapshot(
                "  \(value)  \r\npytest keyword compass\npassword: sample\nSave",
                at: 1_800_000_010
            ),
        ]),
        store: db.moments,
        exclusions: .defaults
    )
    _ = try capture.captureOnce()
    let text = try #require(savedText(try capture.captureOnce()))
    #expect(text.contains("  [REDACTED:password]  \r\npytest keyword compass"))
    #expect(text.contains("password: [REDACTED:password]"))
    #expect(!text.contains("[REDACTED:[REDACTED:"))
}

@Test(arguments: ["one+two", "one%2B"])
func maskShortLinesBeforeDecodingAnAddress(value: String) throws {
    let folder = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
    defer { try? FileManager.default.removeItem(at: folder) }
    let db = try RecallDatabase.open(in: folder, keyStore: InMemoryKeyStore())
    let link = "https://example.org/?next=%3Fpassword%3Dgenerated"
    let capture = CapturePipeline(
        provider: FakeSnapshotProvider([
            makeSnapshot("password: \(value)\nRegion"),
            makeSnapshot("\(value)\nRegion\n\(link)", at: 1_800_000_005),
        ]),
        store: db.moments,
        exclusions: .defaults
    )
    _ = try capture.captureOnce()
    let text = try #require(savedText(try capture.captureOnce()))
    #expect(!text.contains("one"))
    #expect(!text.contains("generated"))
    #expect(text.contains("[REDACTED:password]"))
}

@Test func aDecodedLineKeepsTheSameShortMaskAsItsVisibleCopy() throws {
    let folder = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
    defer { try? FileManager.default.removeItem(at: folder) }
    let db = try RecallDatabase.open(in: folder, keyStore: InMemoryKeyStore())
    let value = "test"
    let link = "https://example.org/?next=%3Fpassword%3Dgenerated"
    let capture = CapturePipeline(
        provider: FakeSnapshotProvider([
            makeSnapshot("password: \(value)\nRegion"),
            makeSnapshot(
                "\(value)\nfirst%0A\(value)%0Alast\npytest\n\(link)",
                at: 1_800_000_005
            ),
        ]),
        store: db.moments,
        exclusions: .defaults
    )
    _ = try capture.captureOnce()
    let text = try #require(savedText(try capture.captureOnce()))
    #expect(text.contains("[REDACTED:password]\nfirst\n[REDACTED:password]\nlast\npytest"))
    #expect(!text.contains("generated"))
}
