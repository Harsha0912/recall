import Foundation
import Testing

@testable import RecallApp

private struct Mac {
    let root = FileManager.default.temporaryDirectory.resolvingSymlinksInPath()
        .appending(path: "recall-advice-\(UUID().uuidString)", directoryHint: .isDirectory)
    var main: URL { root.appending(path: "Applications", directoryHint: .isDirectory) }
    var personal: URL { root.appending(path: "home/Applications", directoryHint: .isDirectory) }
    var home: String { root.appending(path: "home").path }

    @discardableResult
    func put(
        _ folder: URL,
        version: String = "1.0.0",
        revision: String? = "old",
        schema: Any? = 10,
        date: Any? = 1_700_000_000,
        identifier: String = RecallCopy.identifier
    ) throws -> URL {
        let bundle = folder.appending(path: "Recall.app")
        let contents = bundle.appending(path: "Contents")
        try FileManager.default.createDirectory(at: contents, withIntermediateDirectories: true)
        var info: [String: Any] = [
            "CFBundleIdentifier": identifier, "CFBundleShortVersionString": version,
        ]
        info["RecallRevision"] = revision
        info["RecallSchemaVersion"] = schema
        info["RecallCommitDate"] = date
        try PropertyListSerialization.data(fromPropertyList: info, format: .xml, options: 0)
            .write(to: contents.appending(path: "Info.plist"))
        return URL(filePath: bundle.path, directoryHint: .notDirectory)
    }

    func advice(
        version: String = "1.0.0",
        schema: Int? = 10,
        date: Any? = 1_700_000_100,
        isRelease: Bool = true,
        running: [URL] = [],
        sameRelease: Bool = false
    ) throws -> DownloadAdvice {
        let download = try put(
            root.appending(path: "download"),
            version: version,
            revision: "new",
            schema: schema,
            date: date
        )
        return DownloadAdvice.look(
            download: download,
            isRelease: isRelease,
            folders: [main, personal],
            running: running.map { URL(filePath: $0.path, directoryHint: .isDirectory) },
            isSameRelease: { _ in sameRelease }
        )
    }

    func remove() { try? FileManager.default.removeItem(at: root) }
}

private func says(_ advice: DownloadAdvice, home: String = "/Users/example") -> [String] {
    [DownloadLaunch.diskImage, .translocated].map { advice.text(for: $0, home: home) }
}

struct DownloadAdviceTests {
    @Test func aFirstInstallIsToldToDragItInAndHowToAvoidASecondCopy() throws {
        let mac = Mac()
        defer { mac.remove() }
        #expect(try mac.advice() == .install)
        for text in says(.install) {
            #expect(text.contains("in another folder"))
            #expect(text.contains("Open yours first"))
            #expect(!text.contains("Replace"))
        }
        #expect(DownloadAdvice.install.text(for: .diskImage).contains("Eject"))
        #expect(!DownloadAdvice.install.text(for: .translocated).contains("Eject"))
    }

    @Test func movingFromACopyWithAnotherSignerSaysReplaceAndNamesItsFolder() throws {
        let mac = Mac()
        defer { mac.remove() }
        let old = try mac.put(mac.personal)
        let advice = try mac.advice()
        #expect(advice == .replace(old))
        for text in says(advice, home: mac.home) {
            #expect(text.contains("the Applications folder in your home folder"))
            #expect(text.contains("choose Replace"))
            #expect(!text.contains("on’t replace"))
            #expect(text.contains("Quit & Close AI Connections"))
        }
        #expect(advice.text(for: .diskImage, home: mac.home).contains("Eject"))
    }

    @Test func anOlderVersionIsReplacedWithoutDates() throws {
        let mac = Mac()
        defer { mac.remove() }
        for version in ["0.9.0", "1.0.0-rc.4"] {
            let old = try mac.put(mac.main, version: version, date: nil)
            #expect(try mac.advice(date: nil) == .replace(old))
        }
    }

    @Test func atTheSameVersionTheNewerCommitWins() throws {
        let mac = Mac()
        defer { mac.remove() }
        let copy = try mac.put(mac.main, date: 1_700_000_099)
        #expect(try mac.advice() == .replace(copy))
        try mac.put(mac.main, date: 1_700_000_101)
        #expect(try mac.advice() == .keepNewer(copy))
        try mac.put(mac.main, schema: 11, date: 1_600_000_000)
        #expect(try mac.advice() == .keepNewer(copy))
    }

    @Test func withoutTwoDifferentDatesRecallSaysItCannotTell() throws {
        let mac = Mac()
        defer { mac.remove() }
        let copy = try mac.put(mac.personal, date: nil)
        #expect(try mac.advice() == .unsure(copy))
        #expect(try mac.advice(date: nil) == .unsure(copy))
        try mac.put(mac.personal, date: 1_700_000_100)
        #expect(try mac.advice() == .unsure(copy))
        #expect(try mac.advice(date: nil) == .unsure(copy))
        try mac.put(mac.personal, schema: nil)
        #expect(try mac.advice() == .unsure(copy))
        for text in says(.unsure(copy), home: mac.home) {
            #expect(text.contains("the Applications folder in your home folder"))
            #expect(text.contains("can’t tell which copy is newer"))
            #expect(text.contains("Moving to the downloaded version? Replace the one you have."))
            #expect(text.contains("Keep the one you have."))
            #expect(!text.contains("choose Replace"))
        }
    }

    @Test func aDownloadWithoutAHistoryFormatIsNotCalledNewer() throws {
        let mac = Mac()
        defer { mac.remove() }
        let old = try mac.put(mac.main, version: "0.9.0")
        #expect(try mac.advice(schema: nil) == .unsure(old))
        try mac.put(mac.main)
        #expect(try mac.advice(schema: nil) == .unsure(old))
    }

    @Test func theSameCommitFromAnotherSignerIsUnsure() throws {
        let mac = Mac()
        defer { mac.remove() }
        let same = try mac.put(mac.main, revision: "new", date: 1_700_000_100)
        #expect(try mac.advice(sameRelease: false) == .unsure(same))
        #expect(try mac.advice(sameRelease: true) == .keep(same))
    }

    @Test func aDateThatIsInTheFutureOrOddCountsAsMissing() throws {
        let mac = Mac()
        defer { mac.remove() }
        let future = Int(Date().timeIntervalSince1970) + 86_400
        let odd: [Any] = [future, 0, -5, 1_700_000_000.5, true, "1700000000", Date()]
        for date in odd {
            let copy = try mac.put(mac.main, date: date)
            #expect(RecallCopy(at: copy)?.commitDate == nil)
            #expect(try mac.advice() == .unsure(copy))
            try mac.put(mac.main)
            #expect(try mac.advice(date: date) == .unsure(copy))
        }
    }

    @Test(arguments: ["1.0.1", "1.0.10", "2.0.0"])
    func aNewerInstalledCopyIsNeverReplaced(version: String) throws {
        let mac = Mac()
        defer { mac.remove() }
        let newer = try mac.put(mac.main, version: version)
        #expect(try mac.advice() == .keepNewer(newer))
        #expect(says(.keepNewer(newer)).allSatisfy { !$0.contains("choose Replace") })
        #expect(says(.keepNewer(newer)).allSatisfy { $0.contains("keep using yours") })
        try mac.put(mac.personal)
        #expect(try mac.advice() == .keepNewer(newer))
    }

    @Test func aCopyThatWritesANewerHistoryIsNeverReplaced() throws {
        let mac = Mac()
        defer { mac.remove() }
        let newer = try mac.put(mac.main, schema: 11)
        #expect(try mac.advice() == .keepNewer(newer))
        #expect(try mac.advice(version: "1.0.1") == .keepNewer(newer))
    }

    @Test func aHigherVersionIsKeptEvenWithAnOlderHistoryFormat() throws {
        let mac = Mac()
        defer { mac.remove() }
        let newer = try mac.put(mac.main, version: "1.0.1", schema: 9)
        #expect(try mac.advice() == .keepNewer(newer))
    }

    @Test func aNewerCopyRunningElsewhereStopsTheReplacement() throws {
        let mac = Mac()
        defer { mac.remove() }
        try mac.put(mac.main)
        let newer = try mac.put(mac.root.appending(path: "build"), schema: 11)
        #expect(try mac.advice(running: [newer]) == .keepNewer(newer))
        #expect(try mac.advice(isRelease: false, running: [newer]) != .keepNewer(newer))
    }

    @Test func anotherRevisionOfTheSameVersionIsReplaced() throws {
        let mac = Mac()
        defer { mac.remove() }
        let old = try mac.put(mac.main)
        #expect(try mac.advice(sameRelease: true) == .replace(old))
    }

    @Test func anOlderCopyWithoutAHistoryFormatIsNotCalledOlder() throws {
        let mac = Mac()
        defer { mac.remove() }
        let old = try mac.put(mac.main, version: "0.9.0", schema: nil)
        #expect(try mac.advice() == .unsure(old))
    }

    @Test func theMainFolderIsCalledApplications() {
        let bundle = URL(filePath: "/Applications/Recall.app")
        #expect(says(.keep(bundle)).allSatisfy { $0.contains("already have in Applications.") })
    }

    @Test func previewsAreOrderedByNumber() {
        func copy(_ version: String) -> RecallCopy {
            RecallCopy(bundle: URL(filePath: "/x/Recall.app"), version: version, schema: 10)
        }
        #expect(copy("1.0.0").age(against: copy("1.0.0-rc.4")) == .newer)
        #expect(copy("1.0.0-rc.4").age(against: copy("1.0.0")) == .older)
        #expect(copy("1.0.0-rc.10").age(against: copy("1.0.0-rc.9")) == .newer)
        #expect(copy("1.0.0").age(against: copy("1.0.0")) == .unknown)
    }

    @Test func aDownloadThatIsNotAReleaseNeverReplacesAnything() throws {
        let mac = Mac()
        defer { mac.remove() }
        #expect(try mac.advice(isRelease: false) == .keep(nil))
        let old = try mac.put(mac.main, version: "0.9.0")
        #expect(try mac.advice(isRelease: false) == .keep(old))
        try mac.put(mac.personal, version: "0.9.0")
        #expect(try mac.advice(isRelease: false) == .keep(nil))
        for text in says(.keep(nil)) + says(.keep(old)) {
            #expect(!text.contains("choose Replace"))
            #expect(text.contains("on’t replace it"))
        }
    }

    @Test func onlyTheSameReleaseIsKept() throws {
        let mac = Mac()
        defer { mac.remove() }
        let same = try mac.put(mac.main, revision: "new")
        #expect(try mac.advice(sameRelease: true) == .keep(same))
        #expect(try mac.advice(sameRelease: false) == .replace(same))
        #expect(DownloadAdvice.keep(same).text(for: .translocated).contains("and back in"))
    }

    @Test func withTwoCopiesTheRunningOneCounts() throws {
        let mac = Mac()
        defer { mac.remove() }
        try mac.put(mac.main)
        let personal = try mac.put(mac.personal)
        #expect(try mac.advice() == .chooseCopy)
        #expect(says(.chooseCopy).allSatisfy { !$0.contains("Replace") })
        #expect(says(.chooseCopy).allSatisfy { $0.contains("open this download again") })
        #expect(try mac.advice(running: [personal]) == .replace(personal))
        let build = try mac.put(mac.root.appending(path: "build"))
        #expect(try mac.advice(running: [build]) == .replace(build))
        #expect(
            try mac.advice(running: [build, personal]) == .replace(personal)
        )
    }

    @Test func aRunningCopyElsewhereCountsBeforeOneThatIsNotRunning() throws {
        let mac = Mac()
        defer { mac.remove() }
        let tools = try mac.put(mac.root.appending(path: "Tools"))
        let advice = try mac.advice(running: [tools])
        #expect(advice == .replace(tools))
        #expect(says(advice).allSatisfy { $0.contains("/Tools") })
        let main = try mac.put(mac.main)
        #expect(try mac.advice(running: [tools]) == .replace(tools))
        #expect(try mac.advice() == .replace(main))
    }

    @Test func aCopyThatCannotBeReadIsNotAFirstInstall() throws {
        let mac = Mac()
        defer { mac.remove() }
        let odd = try mac.put(mac.main, identifier: "com.example.other")
        #expect(try mac.advice() == .unsure(odd))
        try Data("broken".utf8).write(to: odd.appending(path: "Contents/Info.plist"))
        #expect(try mac.advice() == .unsure(odd))
    }

    @Test func aRenamedCopyNeverGetsAnotherOneReplaced() throws {
        let mac = Mac()
        defer { mac.remove() }
        let old = try mac.put(mac.main)
        let renamed = mac.main.appending(path: "Recall Old.app", directoryHint: .notDirectory)
        try FileManager.default.moveItem(at: old, to: renamed)
        #expect(try mac.advice(running: [renamed]) == .unsure(renamed))
        try mac.put(mac.main, date: nil)
        #expect(try mac.advice(running: [renamed]) == .unsure(renamed))
    }

    @Test func aLinkToTheOtherFolderIsNotASecondCopy() throws {
        let mac = Mac()
        defer { mac.remove() }
        let real = try mac.put(mac.main)
        try FileManager.default.createDirectory(
            at: mac.personal,
            withIntermediateDirectories: true
        )
        try FileManager.default.createSymbolicLink(
            at: mac.personal.appending(path: "Recall.app"),
            withDestinationURL: real
        )
        #expect(try mac.advice() == .replace(real))
    }

    @Test func aRunningDownloadIsNotAnInstalledCopy() {
        let translocated = URL(filePath: "/private/var/folders/x/T/AppTranslocation/z/d/Recall.app")
        #expect(!DownloadLaunch.isInstalled(translocated) { _ in false })
        let image = URL(filePath: "/Volumes/Recall 1.0.0/Recall.app")
        #expect(!DownloadLaunch.isInstalled(image) { _ in true })
        let backup = URL(filePath: "/Volumes/Recall Backup/Recall.app")
        #expect(DownloadLaunch.isInstalled(backup) { _ in false })
    }
}
