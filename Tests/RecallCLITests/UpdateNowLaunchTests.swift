import Darwin
import Foundation
import RecallCore
import RecallKit
import RecallProcessTestSupport
import Testing

private final class Marker {}

private let revision = String(repeating: "13579bdf", count: 5)
private let otherRevision = String(repeating: "2468ace0", count: 5)
private let unavailableLine = "This build of Recall does not include signed updates."

private struct LaunchFixture {
    let root: URL
    let bundle: URL
    let data: URL
    let schema: Int
    let products: URL

    var command: URL { bundle.appendingPathComponent("Contents/MacOS/recall") }

    init(info change: (inout [String: Any]) -> Void = { _ in }) async throws {
        let built = Bundle(for: Marker.self).bundleURL.deletingLastPathComponent()
            .appendingPathComponent("recall")
        try #require(FileManager.default.isExecutableFile(atPath: built.path))
        root = FileManager.default.temporaryDirectory
            .appendingPathComponent("update-now-launch-" + UUID().uuidString.prefix(8))
            .resolvingSymlinksInPath()
        bundle = root.appendingPathComponent("Recall.app", isDirectory: true)
        data = root.appendingPathComponent("data", isDirectory: true)
        let macOS = bundle.appendingPathComponent("Contents/MacOS", isDirectory: true)
        try FileManager.default.createDirectory(at: macOS, withIntermediateDirectories: true)
        try Data().write(to: macOS.appendingPathComponent("RecallApp"))
        try FileManager.default.copyItem(at: built, to: macOS.appendingPathComponent("recall"))
        products = built.deletingLastPathComponent()
        let version = try await Self.output(of: built, ["version", "--schema"])
        schema = try #require(Int(version.trimmingCharacters(in: .whitespacesAndNewlines)))
        try linkFrameworks(into: macOS)
        var info = Self.release(revision: revision, schema: schema)
        change(&info)
        try PropertyListSerialization.data(fromPropertyList: info, format: .xml, options: 0)
            .write(to: bundle.appendingPathComponent("Contents/Info.plist"))
        for folder in ["bin", "rel"] {
            try FileManager.default.createDirectory(
                at: root.appendingPathComponent(folder),
                withIntermediateDirectories: true
            )
        }
        try FileManager.default.createSymbolicLink(
            atPath: root.appendingPathComponent("bin/recall").path,
            withDestinationPath: command.path
        )
        try FileManager.default.createSymbolicLink(
            atPath: root.appendingPathComponent("rel/recall").path,
            withDestinationPath: "../Recall.app/Contents/MacOS/recall"
        )
        try FileManager.default.createDirectory(
            at: data,
            withIntermediateDirectories: false,
            attributes: [.posixPermissions: 0o700]
        )
        try RecordingControl(dataDirectory: data).write(RecordingState())
    }

    static func release(revision: String, schema: Int) -> [String: Any] {
        [
            "CFBundleExecutable": "RecallApp",
            "CFBundleShortVersionString": RecallVersion.current,
            "CFBundleVersion": RecallVersion.current,
            "RecallRevision": revision,
            "RecallSchemaVersion": schema,
        ]
    }

    func writeStatus(
        appPath: String? = nil,
        stamp: String? = revision,
        report: AppUpdateReport? = AppUpdateReport(
            phase: .available,
            line: "",
            requests: AppUpdateReport.requestsVersion
        )
    ) throws {
        var status = AppStatus(
            pid: getpid(),
            version: RecallVersion.current,
            accessibilityTrusted: true,
            state: .recording,
            writtenAt: Date(),
            appPath: appPath ?? bundle.path
        )
        status.launchID = UUID()
        status.buildStamp = stamp.flatMap {
            AppBuildStamp(info: Self.release(revision: $0, schema: schema))
        }
        status.appUpdate = report
        try AppStatusFile.write(status, in: data)
    }

    func follow(_ style: String) async throws -> (code: Int32, out: String) {
        let arguments = ["update-now", "--follow", "--data-dir", data.path]
        let quoted = arguments.map { "'\($0)'" }.joined(separator: " ")
        switch style {
        case "direct": return try await Self.run(command, arguments, root: root)
        case "absoluteLink":
            return try await Self.run(
                root.appendingPathComponent("bin/recall"),
                arguments,
                root: root
            )
        case "relativeLink":
            return try await Self.run(
                root.appendingPathComponent("rel/recall"),
                arguments,
                root: root
            )
        case "path":
            return try await Self.run(shell, ["-f", "-c", "recall \(quoted)"], root: root)
        case "literalLink":
            return try await Self.run(
                shell,
                ["-f", "-c", "'\(root.path)/bin/recall' \(quoted)"],
                root: root
            )
        default:
            return try await Self.run(
                shell,
                ["-f", "-c", "cd '\(root.path)/rel' && ./recall \(quoted)"],
                root: root
            )
        }
    }

    func run(_ executable: URL) async throws -> (code: Int32, out: String) {
        try await Self.run(
            executable,
            ["update-now", "--follow", "--data-dir", data.path],
            root: root
        )
    }

    private var shell: URL { URL(fileURLWithPath: "/bin/zsh") }

    static func output(of executable: URL, _ arguments: [String]) async throws -> String {
        try await run(executable, arguments, root: FileManager.default.temporaryDirectory).out
    }

    static func run(
        _ executable: URL,
        _ arguments: [String],
        root: URL
    ) async throws -> (code: Int32, out: String) {
        let result = try await runProcess(
            executable,
            arguments,
            environment: [
                "PATH": root.appendingPathComponent("bin").path + ":/usr/bin:/bin",
                "HOME": root.path,
                "TMPDIR": FileManager.default.temporaryDirectory.path,
            ]
        )
        return (result.status, result.output)
    }

    func linkFrameworks(into folder: URL) throws {
        let beside = products.appendingPathComponent("SQLCipher.framework")
        guard FileManager.default.fileExists(atPath: beside.path) else { return }
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        try FileManager.default.createSymbolicLink(
            at: folder.appendingPathComponent("SQLCipher.framework"),
            withDestinationURL: beside
        )
    }

    func remove() {
        try? FileManager.default.removeItem(at: root)
    }
}

@Test(arguments: ["direct", "absoluteLink", "relativeLink", "path", "literalLink", "cwdRelative"])
func updateNowFindsItsOwnBundleHoweverItIsLaunched(style: String) async throws {
    let fixture = try await LaunchFixture()
    defer { fixture.remove() }
    try fixture.writeStatus()
    let library = fixture.data.appendingPathComponent("recall.db")
    let libraryBytes = Data("library bytes the command must leave alone".utf8)
    try libraryBytes.write(to: library)

    let result = try await fixture.follow(style)

    #expect(result.out == UpdateNowClient.nothingToFollow + "\n")
    #expect(result.code == 1)
    #expect(try Data(contentsOf: library) == libraryBytes)
    #expect(
        try FileManager.default.contentsOfDirectory(atPath: fixture.data.path)
            .filter { $0.hasPrefix("recall.db") } == ["recall.db"]
    )
    #expect(
        !FileManager.default.fileExists(
            atPath: UpdateNowBox(dataDirectory: fixture.data).folder.path
        )
    )
}

@Test(arguments: ["direct", "absoluteLink", "path"])
func updateNowStillRefusesWrongOrUnsupportedCopiesHoweverItIsLaunched(style: String) async throws {
    let cases: [(String, (inout [String: Any]) -> Void, (LaunchFixture) throws -> Void, String)] = [
        (
            "otherCopy", { _ in },
            { try $0.writeStatus(appPath: $0.root.appendingPathComponent("Other.app").path) },
            UpdateNowClient.otherCopy
        ),
        (
            "otherRevision", { _ in }, { try $0.writeStatus(stamp: otherRevision) },
            UpdateNowClient.otherCopy
        ),
        (
            "adHoc", { $0.removeValue(forKey: "RecallRevision") },
            { try $0.writeStatus(stamp: nil) }, UpdateNowClient.otherCopy
        ),
        (
            "otherSchema",
            { $0["RecallSchemaVersion"] = ($0["RecallSchemaVersion"] as? Int ?? 0) + 1 },
            { try $0.writeStatus() }, UpdateNowClient.otherCopy
        ),
        ("oldApp", { _ in }, { try $0.writeStatus(report: nil) }, UpdateNowClient.oldBuild),
        (
            "unavailable", { _ in },
            {
                try $0.writeStatus(
                    report: AppUpdateReport(phase: .unavailable, line: unavailableLine)
                )
            }, unavailableLine
        ),
    ]
    for (name, info, status, expected) in cases {
        let fixture = try await LaunchFixture(info: info)
        defer { fixture.remove() }
        try status(fixture)

        let result = try await fixture.follow(style)

        #expect(result.out == expected + "\n", "\(name)")
        #expect(result.code == 1, "\(name)")
    }
}

@Test func aMovedOrHardLinkedCommandIsNeverTiedToTheRunningApp() async throws {
    let fixture = try await LaunchFixture()
    defer { fixture.remove() }
    try fixture.writeStatus()

    let loose = fixture.root.appendingPathComponent("loose/recall")
    try FileManager.default.createDirectory(
        at: loose.deletingLastPathComponent(),
        withIntermediateDirectories: true
    )
    try FileManager.default.copyItem(at: fixture.command, to: loose)
    try fixture.linkFrameworks(into: loose.deletingLastPathComponent())
    #expect(try await fixture.run(loose).out == UpdateNowClient.otherCopy + "\n")

    let other = fixture.root.appendingPathComponent("Other.app/Contents/MacOS")
    try FileManager.default.createDirectory(at: other, withIntermediateDirectories: true)
    try FileManager.default.copyItem(
        at: fixture.bundle.appendingPathComponent("Contents/Info.plist"),
        to: other.deletingLastPathComponent().appendingPathComponent("Info.plist")
    )
    try FileManager.default.copyItem(
        at: fixture.command,
        to: other.appendingPathComponent("recall")
    )
    try fixture.linkFrameworks(into: other)
    let repointed = fixture.root.appendingPathComponent("bin/recall")
    try FileManager.default.removeItem(at: repointed)
    try FileManager.default.createSymbolicLink(
        at: repointed,
        withDestinationURL: other.appendingPathComponent("recall")
    )
    #expect(try await fixture.follow("absoluteLink").out == UpdateNowClient.otherCopy + "\n")
    #expect(try await fixture.follow("path").out == UpdateNowClient.otherCopy + "\n")

    let hard = fixture.root.appendingPathComponent("hard/recall")
    try FileManager.default.createDirectory(
        at: hard.deletingLastPathComponent(),
        withIntermediateDirectories: true
    )
    #expect(link(fixture.command.path, hard.path) == 0)
    try fixture.linkFrameworks(into: hard.deletingLastPathComponent())
    #expect(try await fixture.follow("direct").out == UpdateNowClient.otherCopy + "\n")
    #expect(try await fixture.run(hard).out == UpdateNowClient.otherCopy + "\n")
}
