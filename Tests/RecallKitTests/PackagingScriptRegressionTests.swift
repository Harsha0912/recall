import Foundation
import JavaScriptCore
import RecallProcessTestSupport
import RecallTestSupport
import Testing

private let repository = URL(fileURLWithPath: #filePath)
    .deletingLastPathComponent()
    .deletingLastPathComponent()
    .deletingLastPathComponent()

private func copyBuildScripts(to folder: URL) throws {
    let manager = FileManager.default
    let library = "scripts/lib"
    let names = try manager.contentsOfDirectory(
        atPath: repository.appendingPathComponent(library).path
    )
    let files =
        names.map { "\(library)/\($0)" } + [
            "scripts/build-app.sh", "scripts/release-values.sh",
            "Sources/RecallCore/RecallVersion.swift",
        ]
    for file in files {
        let target = folder.appendingPathComponent(file)
        try manager.createDirectory(
            at: target.deletingLastPathComponent(),
            withIntermediateDirectories: true
        )
        try manager.copyItem(at: repository.appendingPathComponent(file), to: target)
    }
}

@Test func packagingBuildsTheAppAfterTheCommand() async throws {
    let folder = temporaryFolder("recall-build-order")
    defer { try? FileManager.default.removeItem(at: folder) }
    try copyBuildScripts(to: folder)
    let tools = folder.appendingPathComponent("tools")
    try FileManager.default.createDirectory(at: tools, withIntermediateDirectories: true)
    let swift = tools.appendingPathComponent("swift")
    let log = folder.appendingPathComponent("calls")
    let fake = """
        #!/bin/bash
        echo "$*" >>"$CALLS"
        [[ "$*" != *--show-bin-path* ]]
        """
    try Data(fake.utf8).write(to: swift)
    try FileManager.default.setAttributes([.posixPermissions: 0o755], ofItemAtPath: swift.path)

    let result = try await runProcess(
        URL(fileURLWithPath: "/bin/bash"),
        [folder.appendingPathComponent("scripts/build-app.sh").path],
        environment: [
            "PATH": "\(tools.path):/usr/bin:/bin",
            "HOME": folder.path,
            "CALLS": log.path,
            "RECALL_VERIFICATION_ONLY": "1",
        ],
        folder: folder
    )

    try #require(FileManager.default.fileExists(atPath: log.path), "\(result.output)")
    let calls = try String(contentsOf: log, encoding: .utf8).split(separator: "\n").map(String.init)
    #expect(
        calls == [
            "build -c release --product recall",
            "build -c release --product RecallApp",
            "build -c release --show-bin-path",
        ],
        "\(result.output)"
    )
    #expect(result.status != 0)
}

private func quitCheck() throws -> String {
    let script = try String(
        contentsOf: repository.appendingPathComponent("scripts/install.sh"),
        encoding: .utf8
    )
    let start = try #require(script.range(of: "terminate_script='"))
    let rest = script[start.upperBound...]
    let end = try #require(rest.range(of: "\n}'"))
    return String(rest[..<end.lowerBound]) + "\n}"
}

private let running = """
    var asked = 0;
    var ObjC = { import: function() {} };
    function running(path, bundleID, missing) {
        const url = {
            isNil: () => false,
            URLByResolvingSymlinksInPath: { path: { js: path } }
        };
        const app = {
            isNil: () => missing,
            executableURL: url,
            bundleIdentifier: { js: bundleID },
            get terminate() { asked += 1; return true; }
        };
        return { NSRunningApplication: {
            runningApplicationWithProcessIdentifier: () => app
        } };
    }
    var $ = null;
    """

private struct QuitCase: Sendable {
    let path: String
    let bundleID: String
    var isGone = false
    let answer: String
    let asked: Int32
}

private let ownPath = "/tmp/fixture/Recall.app/Contents/MacOS/RecallApp"
private let ownID = "test.fixture.recall"
private let quitCases = [
    QuitCase(path: ownPath, bundleID: ownID, answer: "asked", asked: 1),
    QuitCase(path: "/private" + ownPath, bundleID: ownID, answer: "asked", asked: 1),
    QuitCase(
        path: "/tmp/other/Recall.app/Contents/MacOS/RecallApp",
        bundleID: ownID,
        answer: "other",
        asked: 0
    ),
    QuitCase(path: ownPath, bundleID: "test.fixture.other", answer: "other", asked: 0),
    QuitCase(path: ownPath, bundleID: ownID, isGone: true, answer: "gone", asked: 0),
]

@Test(arguments: quitCases.indices)
func theInstallerAsksOnlyTheCopyItReplacesToQuit(index: Int) throws {
    let item = quitCases[index]
    let context = try #require(JSContext())
    context.evaluateScript(running)
    context.evaluateScript(try quitCheck())
    let make = context.objectForKeyedSubscript("running")
    let system = make?.call(withArguments: [item.path, item.bundleID, item.isGone])
    context.setObject(system, forKeyedSubscript: "$" as NSString)
    let run = context.objectForKeyedSubscript("run")
    let answer = run?.call(withArguments: [["42", ownPath, ownID]])
    #expect(context.exception == nil, "\(String(describing: context.exception))")
    #expect(answer?.toString() == item.answer)
    #expect(context.objectForKeyedSubscript("asked")?.toInt32() == item.asked)
}
