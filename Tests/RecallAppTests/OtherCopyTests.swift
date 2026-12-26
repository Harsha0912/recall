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

    @Test func theMessageNamesBothPlacesAndNeverSaysWhichCopyToUse() throws {
        let folders = Folders()
        defer { folders.remove() }
        let installed = try folders.put(folders.main)
        let stray = try folders.put(folders.root.appending(path: "Elsewhere"), schema: 11)
        for (version, schema) in [("1.0.0", 10), ("1.0.0", 11), ("99.0.0", 99), ("0.9.0", nil)]
            as [(String, Int?)]
        {
            let other = try folders.put(folders.personal, version: version, schema: schema)
            let found = try #require(folders.find(running: installed))
            #expect(found.mine.path == installed.path && found.other.path == other.path)
            let text = found.text(home: folders.home)
            #expect(text.contains("The one open now is in \(folders.main.path)."))
            #expect(text.contains("in the Applications folder in your home folder."))

            let fromStray = try #require(folders.find(running: stray)).text(home: folders.home)
            #expect(fromStray.contains("The other one is in \(folders.main.path)."))
            for word in ["newer", " older", "Trash", "Quit", "quit", "Replace", "open the other"] {
                #expect(!text.contains(word))
                #expect(!fromStray.contains(word))
            }
        }
    }

    @MainActor
    @Test func theFoldersAreNeverReadOnTheMainThread() async {
        let expected = OtherCopy(mine: URL(filePath: "/a"), other: URL(filePath: "/b"))
        let found = await OtherCopy.look { Thread.isMainThread ? nil : expected }
        #expect(found == expected)
    }

    @Test func aCopyOpenedFromElsewhereAlsoCounts() throws {
        let folders = Folders()
        defer { folders.remove() }
        let mine = try folders.put(folders.root.appending(path: "Elsewhere"))
        let other = try folders.put(folders.main)
        let found = try #require(folders.find(running: mine))
        #expect(found.other.path == other.path)
        #expect(found.mine.path == mine.path)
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
