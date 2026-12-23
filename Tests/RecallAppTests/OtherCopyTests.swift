import Foundation
import Testing

@testable import RecallApp

private struct Folders {
    let root = FileManager.default.temporaryDirectory.resolvingSymlinksInPath()
        .appending(path: "recall-copies-\(UUID().uuidString)", directoryHint: .isDirectory)
    var home: String { root.appending(path: "home").path }
    var main: URL { root.appending(path: "Applications", directoryHint: .isDirectory) }
    var personal: URL { root.appending(path: "home/Applications", directoryHint: .isDirectory) }

    @discardableResult
    func put(
        _ folder: URL,
        version: String = "1.0.0",
        date: Int? = nil,
        schema: Int? = 10,
        identifier: String = RecallCopy.identifier
    ) throws -> URL {
        let bundle = folder.appending(path: "Recall.app", directoryHint: .isDirectory)
        let contents = bundle.appending(path: "Contents")
        try FileManager.default.createDirectory(at: contents, withIntermediateDirectories: true)
        var info: [String: Any] = [
            "CFBundleIdentifier": identifier, "CFBundleShortVersionString": version,
        ]
        info["RecallSchemaVersion"] = schema
        info["RecallCommitDate"] = date
        try PropertyListSerialization.data(fromPropertyList: info, format: .xml, options: 0)
            .write(to: contents.appending(path: "Info.plist"))
        return bundle
    }

    func find(running: URL) -> OtherCopy? {
        OtherCopy.find(running: running, folders: [main, personal])
    }

    func remove() { try? FileManager.default.removeItem(at: root) }
}

struct OtherCopyTests {
    @Test func oneCopyIsNothingToMention() throws {
        let folders = Folders()
        defer { folders.remove() }
        let mine = try folders.put(folders.main)
        #expect(folders.find(running: mine) == nil)
        try folders.put(folders.personal, identifier: "org.example.other")
        #expect(folders.find(running: mine) == nil)
    }

    @Test func aLinkToTheSameFolderIsNotASecondCopy() throws {
        let folders = Folders()
        defer { folders.remove() }
        let mine = try folders.put(folders.main)
        try FileManager.default.createDirectory(
            at: folders.personal.deletingLastPathComponent(),
            withIntermediateDirectories: true
        )
        try FileManager.default.createSymbolicLink(
            at: folders.personal,
            withDestinationURL: folders.main
        )
        #expect(folders.find(running: mine) == nil)
        #expect(
            folders.find(running: folders.personal.appending(path: "Recall.app")) == nil
        )
    }

    @Test func theOlderCopyIsTheOneToRemove() throws {
        let folders = Folders()
        defer { folders.remove() }
        let older = try folders.put(folders.personal, version: "1.0.0")
        let newer = try folders.put(folders.main, version: "1.0.1")

        let fromNew = try #require(folders.find(running: newer)).text(home: folders.home)
        #expect(fromNew.contains("in the Applications folder in your home folder"))
        #expect(fromNew.contains("This one is newer. Move the other one to the Trash."))

        let fromOld = try #require(folders.find(running: older)).text(home: folders.home)
        #expect(fromOld.contains("The other one is newer."))
        #expect(fromOld.contains("move this older copy to the Trash and open the other one"))
        for text in [fromNew, fromOld] {
            #expect(text.contains("so it stays"))
            #expect(!text.contains("can’t tell"))
        }
    }

    @Test func withoutProofOfAgeRecallDoesNotGuess() throws {
        let folders = Folders()
        defer { folders.remove() }
        let mine = try folders.put(folders.main)
        try folders.put(folders.personal, date: 1_700_000_000)
        let text = try #require(folders.find(running: mine)).text(home: folders.home)
        #expect(text.contains("can’t tell which one is newer"))
        #expect(!text.contains("This one is newer"))
        #expect(!text.contains("The other one is newer"))
    }

    @Test func aCopyOpenedFromElsewhereAlsoCounts() throws {
        let folders = Folders()
        defer { folders.remove() }
        let mine = try folders.put(folders.root.appending(path: "Elsewhere"))
        let other = try folders.put(folders.main)
        let found = try #require(folders.find(running: mine))
        #expect(found.other.bundle.path == other.path)
        #expect(found.mine.bundle.path == mine.path)
    }

    @Test func aCopyOpenedFromElsewhereNeverReplacesTheInstalledOneInTheTrash() throws {
        let folders = Folders()
        defer { folders.remove() }
        let stray = try folders.put(folders.root.appending(path: "Elsewhere"), version: "1.0.1")
        for (version, schema) in [("1.0.0", 10), ("1.0.1", 10), ("1.0.2", 10), ("1.0.2", nil)]
            as [(String, Int?)]
        {
            try folders.put(folders.main, version: version, schema: schema)
            let text = try #require(folders.find(running: stray)).text(home: folders.home)
            #expect(!text.contains("Trash"))
            #expect(text.contains("choose Replace") == (version == "1.0.0"))
            #expect(
                text.contains("open the other one") || text.contains("open that one")
                    || version == "1.0.0"
            )
        }
    }

    @Test func aRenamedCopyInApplicationsCountsAsInstalled() throws {
        let folders = Folders()
        defer { folders.remove() }
        try folders.put(folders.main)
        let renamed = folders.main.appending(path: "Recall 2.app", directoryHint: .isDirectory)
        try FileManager.default.copyItem(
            at: folders.main.appending(path: "Recall.app"),
            to: renamed
        )
        let found = try #require(folders.find(running: renamed))
        #expect(found.isMineInstalled)
        #expect(!found.text(home: folders.home).contains("isn’t in an Applications folder"))
    }

    @Test func aHigherVersionAloneDoesNotMakeACopyNewer() throws {
        let folders = Folders()
        defer { folders.remove() }
        let mine = folders.main
        for (mySchema, otherSchema) in [(nil, 10), (10, nil), (11, 10)] as [(Int?, Int?)] {
            let running = try folders.put(mine, version: "1.0.0", schema: mySchema)
            try folders.put(folders.personal, version: "1.0.1", schema: otherSchema)
            let found = try #require(folders.find(running: running))
            #expect(found.otherAge == .unknown)
            #expect(found.text(home: folders.home).contains("can’t tell which one is newer"))
        }
        let running = try folders.put(mine, version: "1.0.0", schema: 10)
        try folders.put(folders.personal, version: "1.0.0", schema: 11)
        #expect(folders.find(running: running)?.otherAge == .newer)
    }

    @Test func theMenuSaysSoOnlyWhileThereAreTwo() throws {
        let folders = Folders()
        defer { folders.remove() }
        let mine = try folders.put(folders.main)
        try folders.put(folders.personal)
        func line(_ state: MenuState) -> MenuButton? {
            MenuModel.entries(for: state).lazy.compactMap {
                if case .button(let button) = $0, button.action == .explainOtherCopy {
                    return button
                }
                return nil
            }.first
        }
        var state = MenuState()
        #expect(line(state) == nil)
        state.otherCopy = folders.find(running: mine)
        #expect(line(state)?.title == "Two Copies of Recall…")
        #expect(line(state)?.isEnabled == true)
        state.isAway = true
        #expect(line(state)?.isEnabled == false)
    }
}
