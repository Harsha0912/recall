import Foundation
import Testing

private let scripts = ["install.sh", "uninstall.sh", "lib/app-process.sh", "build-app.sh"]

private let shellcheck = ["/opt/homebrew/bin/shellcheck", "/usr/local/bin/shellcheck"]
    .first { FileManager.default.isExecutableFile(atPath: $0) }

private func runTool(_ path: String, _ arguments: [String]) throws -> Int32 {
    let process = Process()
    process.executableURL = URL(fileURLWithPath: path)
    process.arguments = arguments
    process.currentDirectoryURL = ScriptSandbox.repoRoot
    try process.run()
    process.waitUntilExit()
    return process.terminationStatus
}

@Test(arguments: scripts)
func scriptHasValidBashSyntax(script: String) throws {
    #expect(try runTool("/bin/bash", ["-n", "scripts/\(script)"]) == 0)
}

@Test(.enabled(if: shellcheck != nil, "shellcheck is not installed"))
func scriptsPassShellcheck() throws {
    let paths = scripts.map { "scripts/\($0)" }
    #expect(try runTool(shellcheck ?? "", ["-x"] + paths) == 0)
}

@Test func installCopiesTheAppLinksTheCommandAndCanRunTwice() throws {
    let sandbox = try ScriptSandbox()
    defer { sandbox.remove() }

    let first = try sandbox.install()
    #expect(first.status == 0, "\(first.output)")
    #expect(sandbox.exists(sandbox.installedApp.appendingPathComponent("Contents/MacOS/recall")))
    let target = try FileManager.default.destinationOfSymbolicLink(atPath: sandbox.link.path)
    #expect(target == sandbox.installedApp.path + "/Contents/MacOS/recall")
    #expect(first.output.contains("WARNING"), "an unsigned app must get the loud warning")
    #expect(first.output.contains("Add \(sandbox.binDir.path) to your PATH"))
    #expect(first.output.contains("fake recall permissions"))

    let second = try sandbox.install()
    #expect(second.status == 0, "\(second.output)")
    #expect(!sandbox.exists(sandbox.prefix.appendingPathComponent("Recall.app.new")))
}

@Test func installWillNotReplaceACommandThatIsNotItsLink() throws {
    let sandbox = try ScriptSandbox()
    defer { sandbox.remove() }
    try FileManager.default.createDirectory(at: sandbox.binDir, withIntermediateDirectories: true)
    try "someone else's recall".write(to: sandbox.link, atomically: true, encoding: .utf8)

    let refused = try sandbox.install()
    #expect(refused.status != 0)
    #expect(!sandbox.exists(sandbox.installedApp))

    #expect(try sandbox.install(["--force"]).status == 0)
}

@Test func installRejectsAFolderThatIsNotRecallApp() throws {
    let sandbox = try ScriptSandbox()
    defer { sandbox.remove() }
    let result = try sandbox.run(
        "install.sh",
        [
            "--app", sandbox.root.path, "--prefix", sandbox.prefix.path, "--bin-dir",
            sandbox.binDir.path,
        ]
    )
    #expect(result.status != 0)
    #expect(result.output.contains("is not a Recall.app build"))
}

@Test func uninstallKeepsTheDataWhenNobodyCanAnswer() throws {
    let sandbox = try ScriptSandbox()
    defer { sandbox.remove() }
    #expect(try sandbox.install().status == 0)
    try FileManager.default.createDirectory(at: sandbox.dataDir, withIntermediateDirectories: true)

    let result = try sandbox.uninstall()
    #expect(result.status == 0, "\(result.output)")
    #expect(!sandbox.exists(sandbox.installedApp))
    #expect(!sandbox.exists(sandbox.link))
    #expect(sandbox.exists(sandbox.dataDir))
    #expect(sandbox.calls().contains("recall login-item disable"))
    #expect(!sandbox.calls().contains { $0.hasPrefix("security") })
    #expect(result.output.contains("tccutil reset All io.github.harsha0912.recall"))
}

@Test func uninstallWithDeleteDataRemovesTheFolderAndTheTestKeys() throws {
    let sandbox = try ScriptSandbox()
    defer { sandbox.remove() }
    #expect(try sandbox.install().status == 0)
    try FileManager.default.createDirectory(at: sandbox.dataDir, withIntermediateDirectories: true)

    #expect(try sandbox.uninstall(["--delete-data"]).status == 0)
    #expect(!sandbox.exists(sandbox.dataDir))
    let service = ScriptSandbox.testKeychainService
    let securityCalls = sandbox.calls().filter { $0.hasPrefix("security") }
    #expect(
        securityCalls == [
            "security delete-generic-password -s \(service) -a database-key",
            "security delete-generic-password -s \(service) -a media-key",
        ]
    )
}

@Test func aCustomDataFolderAloneNeverDeletesTheKeys() throws {
    let sandbox = try ScriptSandbox()
    defer { sandbox.remove() }
    try FileManager.default.createDirectory(at: sandbox.dataDir, withIntermediateDirectories: true)

    let result = try sandbox.uninstall(["--delete-data"], keychainService: nil)
    #expect(result.status == 0, "\(result.output)")
    #expect(!sandbox.exists(sandbox.dataDir))
    #expect(sandbox.calls().isEmpty)
    #expect(result.output.contains("Keeping the Keychain keys"))
}

@Test func dryRunChangesNothing() throws {
    let sandbox = try ScriptSandbox()
    defer { sandbox.remove() }
    #expect(try sandbox.install().status == 0)
    try FileManager.default.createDirectory(at: sandbox.dataDir, withIntermediateDirectories: true)

    let result = try sandbox.uninstall(["--delete-data", "--dry-run"])
    #expect(result.status == 0, "\(result.output)")
    #expect(sandbox.exists(sandbox.installedApp))
    #expect(sandbox.exists(sandbox.link))
    #expect(sandbox.exists(sandbox.dataDir))
    #expect(sandbox.calls() == ["recall permissions"], "only install.sh may have called anything")
    #expect(result.output.contains("would run: rm -rf \(sandbox.dataDir.path)"))
}

@Test func uninstallLeavesARecallLinkThatPointsElsewhere() throws {
    let sandbox = try ScriptSandbox()
    defer { sandbox.remove() }
    try FileManager.default.createDirectory(at: sandbox.binDir, withIntermediateDirectories: true)
    try FileManager.default.createSymbolicLink(
        atPath: sandbox.link.path,
        withDestinationPath: "/usr/bin/true"
    )

    #expect(try sandbox.uninstall(["--keep-data"]).status == 0)
    #expect(
        try FileManager.default.destinationOfSymbolicLink(atPath: sandbox.link.path)
            == "/usr/bin/true"
    )
}
