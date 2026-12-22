import Foundation
import Testing

@testable import RecallApp

struct DownloadAdviceTests {
    private static let main = "/Applications/Recall.app"
    private static let personal = "/Users/example/Applications/Recall.app"

    private func copy(
        _ path: String,
        _ version: String = "1.0.0",
        revision: String? = "old",
        signed: Bool = false
    ) -> RecallCopy {
        RecallCopy(
            bundle: URL(filePath: path, directoryHint: .isDirectory),
            version: version,
            revision: revision,
            isDeveloperID: signed
        )
    }

    private func advice(
        _ installed: [RecallCopy],
        download version: String = "1.0.0",
        signed: Bool = true,
        running: String? = nil
    ) -> DownloadAdvice {
        DownloadAdvice.choose(
            download: copy(
                "/Volumes/Recall 1.0.0/Recall.app",
                version,
                revision: "new",
                signed: signed
            ),
            installed: installed,
            running: running.map { URL(filePath: $0, directoryHint: .isDirectory) }
        )
    }

    @Test func aFirstInstallIsToldToDragItIn() {
        #expect(advice([]) == .install)
    }

    @Test func movingFromACopyWithAnotherSignerSaysReplaceAndNamesItsFolder() {
        let old = copy(Self.personal)
        #expect(advice([old]) == .replace(old.bundle))
        let text = advice([old]).text(home: "/Users/example")
        #expect(text.contains("the Applications folder in your home folder"))
        #expect(text.contains("choose Replace"))
        #expect(!text.contains("Don’t replace"))
    }

    @Test func aPreviewIsReplacedByItsRelease() {
        let old = copy(Self.main, "1.0.0-rc.4")
        #expect(advice([old]) == .replace(old.bundle))
    }

    @Test func aNewerInstalledCopyIsNeverReplaced() {
        for version in ["1.0.1", "1.0.10", "2.0.0"] {
            let newer = copy(Self.main, version)
            #expect(advice([newer]) == .keepNewer(newer.bundle))
            #expect(!advice([newer]).text().contains("choose Replace"))
        }
        let release = copy(Self.main, "1.0.0")
        #expect(advice([release], download: "1.0.0-rc.4") == .keepNewer(release.bundle))
        let preview = copy(Self.main, "1.0.0-rc.10")
        #expect(advice([preview], download: "1.0.0-rc.9") == .keepNewer(preview.bundle))
    }

    @Test func aDownloadWithoutADeveloperIDSignatureNeverReplacesACopy() {
        let old = copy(Self.main, "0.9.0")
        #expect(advice([old], signed: false) == .keep(old.bundle))
    }

    @Test func theSameSignedCopyIsKeptButTheSameCodeFromAnotherSignerIsReplaced() {
        let same = copy(Self.main, revision: "new", signed: true)
        #expect(advice([same]) == .keep(same.bundle))
        let local = copy(Self.main, revision: "new")
        #expect(advice([local]) == .replace(local.bundle))
    }

    @Test func withTwoCopiesTheRunningOneCounts() {
        let both = [copy(Self.main), copy(Self.personal)]
        #expect(advice(both) == .chooseCopy)
        #expect(advice(both, running: Self.personal) == .replace(both[1].bundle))
    }

    @Test func aCopyInAnotherFolderIsNamedByItsPath() {
        let other = copy("/Users/example/Tools/Recall.app")
        #expect(advice([other]).text(home: "/Users/example").contains("/Users/example/Tools"))
    }

    @Test func readsACopyFromDiskAndIgnoresOtherApps() throws {
        let root = FileManager.default.temporaryDirectory.appending(path: UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: root) }
        let bundle = root.appending(path: "Recall.app", directoryHint: .isDirectory)
        #expect(RecallCopy(at: bundle) == nil)
        let contents = bundle.appending(path: "Contents")
        try FileManager.default.createDirectory(at: contents, withIntermediateDirectories: true)
        for identifier in [RecallCopy.identifier, "com.example.other"] {
            let info = [
                "CFBundleIdentifier": identifier, "CFBundleShortVersionString": "1.2.3",
                "RecallRevision": "abc",
            ]
            try PropertyListSerialization.data(fromPropertyList: info, format: .xml, options: 0)
                .write(to: contents.appending(path: "Info.plist"))
            let read = RecallCopy(at: bundle) { _ in true }
            guard identifier == RecallCopy.identifier else {
                #expect(read == nil)
                continue
            }
            #expect(read?.version == "1.2.3")
            #expect(read?.revision == "abc")
            #expect(read?.isDeveloperID == true)
        }
        #expect(RecallCopy(at: bundle) == nil)
    }

    @Test func aRunningDownloadIsNotAnInstalledCopy() {
        for path in [
            "/Volumes/Recall 1.0.0/Recall.app",
            "/private/var/folders/x/y/T/AppTranslocation/z/d/Recall.app",
        ] {
            #expect(!DownloadLaunch.isInstalled(URL(filePath: path)))
        }
        #expect(DownloadLaunch.isInstalled(URL(filePath: Self.main)))
    }
}
