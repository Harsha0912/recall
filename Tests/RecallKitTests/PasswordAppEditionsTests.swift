import Foundation
import RecallAudio
import RecallCore
import RecallStorage
import Testing

@testable import RecallKit
@testable import RecallScreen

private let editions = [
    "com.callpod.keepermac.lite",
    "com.keepersecurity.safari.keeperfill",
    "com.lastpass.lastpassforsafari",
    "com.lastpass.lastpassmacdesktop",
    "com.markmcguill.strongbox.graphene",
    "com.nordpass.safari.app.password.manager",
    "in.sinew.Enpass-Desktop.App",
    "me.proton.pass.catalyst",
]
private let neighbors = [
    "com.callpod.keepermac.litebox",
    "com.lastpass.lastpassmacdesktops",
    "com.nordvpn.NordVPN",
    "in.sinew.Enpass-Desktops.App",
    "me.proton.mail.catalyst",
]
private let settings: [String?] = [
    nil,
    #"{"excludedBundleIDs":["com.example.Mine"],"excludedHosts":["mine.example"]}"#,
    #"{"claudeHiddenBundleIDs":["com.lastpass.lastpassmacdesktop","com.example.Mine"]}"#,
]

private func loaded(_ json: String?) throws -> ExclusionList {
    let folder = FileManager.default.temporaryDirectory
        .appendingPathComponent("recall-app-editions-\(UUID().uuidString)")
    try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
    defer { try? FileManager.default.removeItem(at: folder) }
    if let json { try Data(json.utf8).write(to: ConfigFile.url(in: folder)) }
    return try ConfigFile.load(dataDirectory: folder).exclusions
}

private func savesText(of bundleID: String, with list: ExclusionList) throws -> Bool {
    let folder = FileManager.default.temporaryDirectory
        .appendingPathComponent("recall-app-editions-\(UUID().uuidString)")
    defer { try? FileManager.default.removeItem(at: folder) }
    let store = try RecallDatabase.open(in: folder, keyStore: InMemoryKeyStore()).moments
    let pipeline = CapturePipeline(
        provider: FakeSnapshotProvider([makeSnapshot("Orchard plan", bundleID: bundleID)]),
        store: store,
        exclusions: list
    )
    try pipeline.captureOnce()
    try pipeline.finishHeld()
    return try !store.search("orchard").isEmpty
}

private func isInVideo(_ bundleID: String, with list: ExclusionList) -> Bool {
    CaptureFilterPlan.make(
        apps: [ScreenApp(processID: 42, bundleID: bundleID)],
        windows: [ScreenWindow(windowID: 9, processID: 42, title: "Orchard")],
        exclusions: list,
        ownProcessID: 1
    ).includedProcessIDs == [42]
}

private func isInSound(_ bundleID: String, silenced: Set<String>) -> Bool {
    SystemAudioExclusions.processIDs(running: [(42, bundleID)], silenced: silenced).isEmpty
}

@Test(arguments: editions, settings)
func everyEditionOfAListedPasswordAppIsLeftOut(bundleID: String, json: String?) throws {
    let list = try loaded(json)
    #expect(list.bundleIDs.contains(bundleID))
    #expect(try !savesText(of: bundleID, with: list))
    #expect(!isInVideo(bundleID, with: list))
    #expect(!isInSound(bundleID, silenced: list.bundleIDs))
    #expect(!isInSound(bundleID, silenced: list.effectiveBundleIDs))
    #expect(
        list.exclusionReason(bundleID: bundleID, windowTitle: "", url: nil)
            == .blockedApp(bundleID: bundleID)
    )
}

@Test(arguments: neighbors, settings)
func appsWithSimilarIdentifiersAreStillRecorded(bundleID: String, json: String?) throws {
    let list = try loaded(json)
    #expect(try savesText(of: bundleID, with: list))
    #expect(isInVideo(bundleID, with: list))
    #expect(isInSound(bundleID, silenced: list.effectiveBundleIDs))
}

@Test func entriesOfOnesOwnStayBesideTheLongerList() throws {
    let list = try loaded(settings[1])
    #expect(list.bundleIDs == ExclusionList.defaults.bundleIDs.union(["com.example.Mine"]))
    #expect(list.hosts.contains("mine.example"))
    #expect(try !savesText(of: "com.example.Mine", with: list))
}
