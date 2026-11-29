import Foundation
import RecallCore
import RecallKit
import RecallScreen
import RecallStorage
import Testing

/// Hands out snapshots from a list, one per call, like a screen that changes
/// on cue. Returns nil once the list runs out.
final class FakeSnapshotProvider: ScreenSnapshotProvider {
    private var snapshots: [ScreenSnapshot]

    init(_ snapshots: [ScreenSnapshot]) {
        self.snapshots = snapshots
    }

    func snapshot() throws -> ScreenSnapshot? {
        snapshots.isEmpty ? nil : snapshots.removeFirst()
    }
}

func makeSnapshot(
    _ text: String,
    app: String = "Notes",
    bundleID: String = "com.apple.Notes",
    title: String = "Shopping list",
    url: String? = nil
) -> ScreenSnapshot {
    ScreenSnapshot(
        appName: app,
        bundleID: bundleID,
        windowTitle: title,
        url: url,
        text: text,
        capturedAt: Date(timeIntervalSince1970: 1_800_000_000)
    )
}

/// A pipeline over a fresh encrypted database in a temp folder. The key
/// lives in memory, so tests never touch the Keychain.
func makePipeline(_ snapshots: [ScreenSnapshot]) throws -> CapturePipeline {
    let folder = FileManager.default.temporaryDirectory
        .appendingPathComponent("recall-kit-tests-\(UUID().uuidString)")
    let store = try MomentStore.open(in: folder, keyStore: InMemoryKeyStore())
    return CapturePipeline(
        provider: FakeSnapshotProvider(snapshots),
        store: store,
        exclusions: .defaults
    )
}

@Test func secretInTextIsStoredRedacted() throws {
    let card = ["4242", "4242", "4242", "4242"].joined(separator: " ")
    let pipeline = try makePipeline([makeSnapshot("Pay with \(card) today, password: hunter2")])

    try pipeline.captureOnce()

    let stored = try #require(try pipeline.store.search("pay").first?.moment)
    #expect(!stored.text.contains("4242"))
    #expect(!stored.text.contains("hunter2"))
    #expect(stored.text.contains("[REDACTED:card]"))
    #expect(stored.text.contains("[REDACTED:password]"))
}

@Test func secretsInTitleAndURLAreRedactedToo() throws {
    let snapshot = makeSnapshot(
        "release notes",
        app: "Safari",
        bundleID: "com.apple.Safari",
        title: "password: hunter2",
        url: "https://admin:hunter2@example.com/notes"
    )
    let pipeline = try makePipeline([snapshot])

    let outcome = try pipeline.captureOnce()

    guard case .saved(let moment) = outcome else {
        Issue.record("expected a saved moment, got \(outcome)")
        return
    }
    #expect(!moment.windowTitle.contains("hunter2"))
    #expect(moment.url?.contains("hunter2") == false)
    #expect(try pipeline.store.search("release").first?.moment == moment)
}

@Test func excludedAppStoresNothing() throws {
    let pipeline = try makePipeline([
        makeSnapshot("vault items", app: "1Password", bundleID: "com.1password.1password")
    ])

    let outcome = try pipeline.captureOnce()

    #expect(outcome == .excluded(.blockedApp(bundleID: "com.1password.1password")))
    #expect(try pipeline.store.count() == 0)
}

@Test func privateWindowAndBlockedSiteStoreNothing() throws {
    let pipeline = try makePipeline([
        makeSnapshot("secret tab", app: "Chrome", title: "New Tab - Incognito"),
        makeSnapshot("balance", app: "Chrome", url: "https://www.chase.com/accounts"),
    ])

    #expect(try pipeline.captureOnce() == .excluded(.privateWindow))
    #expect(try pipeline.captureOnce() == .excluded(.blockedHost("chase.com")))
    #expect(try pipeline.store.count() == 0)
}

@Test func unchangedSnapshotIsStoredOnce() throws {
    let pipeline = try makePipeline([makeSnapshot("same text"), makeSnapshot("same text")])

    try pipeline.captureOnce()
    let second = try pipeline.captureOnce()

    #expect(second == .unchanged)
    #expect(try pipeline.store.count() == 1)
}

@Test func changedSnapshotIsStoredTwice() throws {
    let pipeline = try makePipeline([makeSnapshot("first draft"), makeSnapshot("second draft")])

    try pipeline.captureOnce()
    try pipeline.captureOnce()

    #expect(try pipeline.store.count() == 2)
}

@Test func searchFindsTheStoredMoment() throws {
    let pipeline = try makePipeline([makeSnapshot("Flight to Hyderabad leaves at nine")])

    try pipeline.captureOnce()
    let hits = try pipeline.store.search("hyderabad")

    #expect(hits.count == 1)
    #expect(hits.first?.moment.appName == "Notes")
    #expect(hits.first?.moment.windowTitle == "Shopping list")
    #expect(hits.first?.snippet.contains("**Hyderabad**") == true)
}

@Test func emptyScreenStoresNothing() throws {
    let pipeline = try makePipeline([makeSnapshot("", title: "")])

    #expect(try pipeline.captureOnce() == .nothingOnScreen)
    #expect(try pipeline.captureOnce() == .nothingOnScreen)
    #expect(try pipeline.store.count() == 0)
}
