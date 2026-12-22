import Foundation
import Testing

@testable import RecallApp

private func withApp(
    _ name: String,
    bundleID: String?,
    _ body: (URL) throws -> Void
) throws {
    let folder = FileManager.default.temporaryDirectory
        .appendingPathComponent("recall-hidden-app-\(UUID().uuidString)")
    defer { try? FileManager.default.removeItem(at: folder) }
    let app = folder.appendingPathComponent("\(name).app")
    let contents = app.appendingPathComponent("Contents")
    try FileManager.default.createDirectory(at: contents, withIntermediateDirectories: true)
    var info = ["CFBundleName": name, "CFBundlePackageType": "APPL"]
    info["CFBundleIdentifier"] = bundleID
    try PropertyListSerialization.data(fromPropertyList: info, format: .xml, options: 0)
        .write(to: contents.appendingPathComponent("Info.plist"))
    try body(app)
}

@Test func theChosenAppIsHiddenByItsOwnIdentifier() throws {
    let bundleID = "invalid.recall.Sample-\(UUID().uuidString)"
    try withApp("Sample Notes", bundleID: bundleID) { url in
        let choice = FrontApp.choice(.success(url), own: "invalid.recall.self")
        #expect(choice.app?.bundleID == bundleID)
        #expect(choice.app?.name.hasPrefix("Sample Notes") == true)
        #expect(choice.problem == nil)
    }
}

@Test func anAppThatCannotBeUsedHidesNothingAndSaysSo() throws {
    try withApp("Nameless", bundleID: nil) { url in
        let choice = FrontApp.choice(.success(url), own: "invalid.recall.self")
        #expect(choice.app == nil)
        #expect(choice.problem?.contains("identify") == true)
    }
    try withApp("Recall", bundleID: "invalid.recall.Self") { url in
        let choice = FrontApp.choice(.success(url), own: "invalid.recall.self")
        #expect(choice.app == nil)
        #expect(choice.problem?.contains("itself") == true)
    }
    let failed = FrontApp.choice(.failure(CocoaError(.fileReadNoPermission)), own: nil)
    #expect(failed.app == nil)
    #expect(failed.problem?.contains("nothing changed") == true)
}

@Test func theRunningAppsAreListedOnceByNameWithoutRecall() {
    let listed = FrontApp.listed(
        [
            ("Notes", "invalid.app.notes"), ("Recall", "invalid.recall.self"),
            ("Mail 10", "invalid.app.mail10"), ("Notes", "invalid.app.Notes"),
            ("Mail 2", "invalid.app.mail2"), (nil, "invalid.app.zebra"), ("Lost", nil),
        ],
        own: "invalid.recall.Self"
    )
    #expect(listed.map(\.name) == ["invalid.app.zebra", "Mail 2", "Mail 10", "Notes"])
    #expect(
        listed.map(\.bundleID) == [
            "invalid.app.zebra", "invalid.app.mail2", "invalid.app.mail10", "invalid.app.notes",
        ]
    )
}
