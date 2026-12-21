import Darwin
import Foundation
import RecallCore
import RecallStorage
import Testing

@testable import RecallKit

private let revision = String(repeating: "0123456789abcdef", count: 2) + "01234567"

private struct FixtureCopy {
    let root: URL
    let bundle: URL

    var command: URL { bundle.appendingPathComponent("Contents/MacOS/recall") }
    var plist: URL { bundle.appendingPathComponent("Contents/Info.plist") }

    init(name: String = "Recall.app", info: [String: Any]? = FixtureCopy.release) throws {
        root = FileManager.default.temporaryDirectory
            .appendingPathComponent(
                "running-copy-" + UUID().uuidString.prefix(8),
                isDirectory: true
            )
            .resolvingSymlinksInPath()
        bundle = root.appendingPathComponent(name, isDirectory: true)
        let macOS = bundle.appendingPathComponent("Contents/MacOS", isDirectory: true)
        try FileManager.default.createDirectory(at: macOS, withIntermediateDirectories: true)
        try Data("app".utf8).write(to: macOS.appendingPathComponent("RecallApp"))
        try Data("command".utf8).write(to: macOS.appendingPathComponent("recall"))
        if let info {
            try PropertyListSerialization.data(fromPropertyList: info, format: .xml, options: 0)
                .write(to: plist)
        }
    }

    static var release: [String: Any] {
        [
            "CFBundleExecutable": "RecallApp",
            "CFBundleShortVersionString": RecallVersion.current,
            "CFBundleVersion": RecallVersion.current,
            "RecallRevision": revision,
            "RecallSchemaVersion": Schema.latestVersion,
        ]
    }

    func identity(of path: String) -> (device: UInt64, inode: UInt64) {
        var info = stat()
        _ = lstat(path, &info)
        return (UInt64(UInt32(bitPattern: info.st_dev)), UInt64(info.st_ino))
    }

    func resolve(_ path: String? = nil, as file: String? = nil) -> RunningCommandCopy? {
        let running = identity(of: file ?? command.path)
        return RunningCommandCopy.resolve(
            executable: path ?? command.path,
            device: running.device,
            inode: running.inode
        )
    }

    func remove() {
        try? FileManager.default.removeItem(at: root)
    }
}

@Test func theCommandInsideARecallBundleNamesThatBundleAndItsBuild() throws {
    let copy = try FixtureCopy()
    defer { copy.remove() }

    let found = try #require(copy.resolve())

    #expect(found.appPath == copy.bundle.path)
    #expect(found.build == AppBuildStamp(info: FixtureCopy.release))
    #expect(found.build?.revision == revision)
    #expect(found.build?.verificationOnly == false)
}

@Test func aBundleWithoutAReleaseStampIsNamedWithoutABuild() throws {
    var adHoc = FixtureCopy.release
    adHoc.removeValue(forKey: "RecallRevision")
    var otherSchema = FixtureCopy.release
    otherSchema["RecallSchemaVersion"] = Schema.latestVersion + 1
    var otherVersion = FixtureCopy.release
    otherVersion["CFBundleVersion"] = "0.0.1"
    for info in [adHoc, otherSchema, otherVersion] as [[String: Any]?] + [nil] {
        let copy = try FixtureCopy(info: info)
        defer { copy.remove() }
        let found = try #require(copy.resolve())
        #expect(found.appPath == copy.bundle.path)
        #expect(found.build == nil)
    }

    let damaged = try FixtureCopy()
    defer { damaged.remove() }
    try Data("not a plist".utf8).write(to: damaged.plist)
    #expect(damaged.resolve()?.build == nil)

    let linked = try FixtureCopy()
    defer { linked.remove() }
    let elsewhere = linked.root.appendingPathComponent("Info.plist")
    try FileManager.default.moveItem(at: linked.plist, to: elsewhere)
    try FileManager.default.createSymbolicLink(at: linked.plist, withDestinationURL: elsewhere)
    #expect(linked.resolve()?.build == nil)
}

@Test func onlyTheRunningFileAtItsOwnPathInsideABundleIsAccepted() throws {
    let copy = try FixtureCopy()
    defer { copy.remove() }
    let running = copy.identity(of: copy.command.path)

    let replaced = copy.root.appendingPathComponent("replacement")
    try Data("other".utf8).write(to: replaced)
    let other = copy.identity(of: replaced.path)
    #expect(
        RunningCommandCopy.resolve(
            executable: copy.command.path,
            device: running.device,
            inode: other.inode
        ) == nil
    )
    #expect(
        RunningCommandCopy.resolve(
            executable: copy.command.path,
            device: running.device &+ 1,
            inode: running.inode
        ) == nil
    )

    let binLink = copy.root.appendingPathComponent("bin/recall")
    try FileManager.default.createDirectory(
        at: binLink.deletingLastPathComponent(),
        withIntermediateDirectories: true
    )
    try FileManager.default.createSymbolicLink(at: binLink, withDestinationURL: copy.command)
    #expect(copy.resolve(binLink.path) == nil)

    let dotted = copy.bundle.path + "/Contents/MacOS/../MacOS/recall"
    #expect(copy.resolve(dotted) == nil)
    #expect(copy.resolve("Recall.app/Contents/MacOS/recall") == nil)

    let hardLink = copy.root.appendingPathComponent("loose-recall")
    #expect(link(copy.command.path, hardLink.path) == 0)
    #expect(copy.resolve() == nil)
    #expect(copy.resolve(hardLink.path) == nil)
}

@Test func aCommandOutsideTheRecallLayoutIsNeverTiedToABundle() throws {
    let copy = try FixtureCopy()
    defer { copy.remove() }
    let macOS = copy.bundle.appendingPathComponent("Contents/MacOS")

    let renamed = macOS.appendingPathComponent("recall-old")
    try FileManager.default.copyItem(at: copy.command, to: renamed)
    #expect(copy.resolve(renamed.path, as: renamed.path) == nil)

    let resources = copy.bundle.appendingPathComponent("Contents/Resources/recall")
    try FileManager.default.createDirectory(
        at: resources.deletingLastPathComponent(),
        withIntermediateDirectories: true
    )
    try FileManager.default.copyItem(at: copy.command, to: resources)
    #expect(copy.resolve(resources.path, as: resources.path) == nil)

    let loose = copy.root.appendingPathComponent("Recall/Contents/MacOS/recall")
    try FileManager.default.createDirectory(
        at: loose.deletingLastPathComponent(),
        withIntermediateDirectories: true
    )
    try FileManager.default.copyItem(at: copy.command, to: loose)
    #expect(copy.resolve(loose.path, as: loose.path) == nil)

    let target = try FixtureCopy(name: "Real.app")
    defer { target.remove() }
    let linkedBundle = copy.root.appendingPathComponent("Linked.app")
    try FileManager.default.createSymbolicLink(at: linkedBundle, withDestinationURL: target.bundle)
    let throughLink = linkedBundle.appendingPathComponent("Contents/MacOS/recall").path
    #expect(copy.resolve(throughLink, as: target.command.path) == nil)

    let linkedMacOS = try FixtureCopy(name: "Parts.app")
    defer { linkedMacOS.remove() }
    let realMacOS = linkedMacOS.root.appendingPathComponent("MacOS-real")
    try FileManager.default.moveItem(
        at: linkedMacOS.bundle.appendingPathComponent("Contents/MacOS"),
        to: realMacOS
    )
    try FileManager.default.createSymbolicLink(
        at: linkedMacOS.bundle.appendingPathComponent("Contents/MacOS"),
        withDestinationURL: realMacOS
    )
    #expect(
        linkedMacOS.resolve(as: realMacOS.appendingPathComponent("recall").path) == nil
    )
}

@Test func theTestRunnerItselfIsNotARecallCommand() {
    #expect(RunningCommandCopy.current() == nil)
}
