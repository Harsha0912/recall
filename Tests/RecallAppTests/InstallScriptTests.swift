import Foundation
import Testing

private let scripts = ["install.sh", "uninstall.sh", "lib/app-process.sh", "build-app.sh"]

private let shellcheck = ["/opt/homebrew/bin/shellcheck", "/usr/local/bin/shellcheck"]
    .first { FileManager.default.isExecutableFile(atPath: $0) }

private func runTool(_ path: String, _ arguments: [String]) async throws -> Int32 {
    try await offTheTestThreads {
        let process = Process()
        process.executableURL = URL(fileURLWithPath: path)
        process.arguments = arguments
        process.currentDirectoryURL = ScriptSandbox.repoRoot
        try process.run()
        process.waitUntilExit()
        return process.terminationStatus
    }
}

@Test(arguments: scripts)
func scriptHasValidBashSyntax(script: String) async throws {
    #expect(try await runTool("/bin/bash", ["-n", "scripts/\(script)"]) == 0)
}

@Test(.enabled(if: shellcheck != nil, "shellcheck is not installed"))
func scriptsPassShellcheck() async throws {
    let paths = scripts.map { "scripts/\($0)" }
    #expect(try await runTool(shellcheck ?? "", ["-x"] + paths) == 0)
}

@Test func installCopiesTheAppLinksTheCommandAndCanRunTwice() async throws {
    let sandbox = try ScriptSandbox()
    defer { sandbox.remove() }

    let first = try await sandbox.install()
    #expect(first.status == 0, "\(first.output)")
    #expect(sandbox.exists(sandbox.installedApp.appendingPathComponent("Contents/MacOS/recall")))
    let target = try FileManager.default.destinationOfSymbolicLink(atPath: sandbox.link.path)
    #expect(target == sandbox.installedApp.path + "/Contents/MacOS/recall")
    #expect(first.output.contains("WARNING"), "an unsigned app must get the loud warning")
    #expect(first.output.contains("Add \(sandbox.binDir.path) to your PATH"))
    #expect(first.output.contains("fake recall permissions"))

    let second = try await sandbox.install()
    #expect(second.status == 0, "\(second.output)")
    #expect(!sandbox.exists(sandbox.prefix.appendingPathComponent("Recall.app.new")))
}

@Test func installWillNotReplaceACommandThatIsNotItsLink() async throws {
    let sandbox = try ScriptSandbox()
    defer { sandbox.remove() }
    try FileManager.default.createDirectory(at: sandbox.binDir, withIntermediateDirectories: true)
    try "someone else's recall".write(to: sandbox.link, atomically: true, encoding: .utf8)

    let refused = try await sandbox.install()
    #expect(refused.status != 0)
    #expect(!sandbox.exists(sandbox.installedApp))

    #expect(try await sandbox.install(["--force"]).status == 0)
}

@Test func installRejectsAFolderThatIsNotRecallApp() async throws {
    let sandbox = try ScriptSandbox()
    defer { sandbox.remove() }
    let result = try await sandbox.run(
        "install.sh",
        [
            "--app", sandbox.root.path, "--prefix", sandbox.prefix.path, "--bin-dir",
            sandbox.binDir.path,
        ]
    )
    #expect(result.status != 0)
    #expect(result.output.contains("is not a Recall.app build"))
}

@Test func uninstallKeepsTheDataWhenNobodyCanAnswer() async throws {
    let sandbox = try ScriptSandbox()
    defer { sandbox.remove() }
    #expect(try await sandbox.install().status == 0)
    try FileManager.default.createDirectory(at: sandbox.dataDir, withIntermediateDirectories: true)

    let result = try await sandbox.uninstall()
    #expect(result.status == 0, "\(result.output)")
    #expect(!sandbox.exists(sandbox.installedApp))
    #expect(!sandbox.exists(sandbox.link))
    #expect(sandbox.exists(sandbox.dataDir))
    #expect(sandbox.calls().contains("recall login-item disable"))
    #expect(!sandbox.calls().contains { $0.hasPrefix("security") })
    #expect(result.output.contains("tccutil reset All io.github.harsha0912.recall"))
}

@Test func uninstallWithDeleteDataRemovesTheFolderAndTheTestKeys() async throws {
    let sandbox = try ScriptSandbox()
    defer { sandbox.remove() }
    #expect(try await sandbox.install().status == 0)
    let digests = sandbox.dataDir.appendingPathComponent("digests")
    try FileManager.default.createDirectory(at: digests, withIntermediateDirectories: true)
    try Data("# Digest".utf8).write(to: digests.appendingPathComponent("2026-12-11.md.enc"))

    #expect(try await sandbox.uninstall(["--delete-data"]).status == 0)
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

@Test func aCustomDataFolderAloneNeverDeletesTheKeys() async throws {
    let sandbox = try ScriptSandbox()
    defer { sandbox.remove() }
    try FileManager.default.createDirectory(at: sandbox.dataDir, withIntermediateDirectories: true)

    let result = try await sandbox.uninstall(["--delete-data"], keychainService: nil)
    #expect(result.status == 0, "\(result.output)")
    #expect(!sandbox.exists(sandbox.dataDir))
    #expect(sandbox.calls().isEmpty)
    #expect(result.output.contains("Keeping the Keychain keys"))
}

@Test func deleteDataWillNotDeleteAGitCheckout() async throws {
    let sandbox = try ScriptSandbox()
    defer { sandbox.remove() }
    let git = sandbox.dataDir.appendingPathComponent(".git")
    try FileManager.default.createDirectory(at: git, withIntermediateDirectories: true)

    let result = try await sandbox.uninstall(["--delete-data"])

    #expect(result.status != 0, "\(result.output)")
    #expect(sandbox.exists(git))
    #expect(!sandbox.calls().contains { $0.hasPrefix("security") })
}

@Test func deleteDataWillNotDeleteTheHomeFolder() async throws {
    let sandbox = try ScriptSandbox()
    defer { sandbox.remove() }
    let keep = sandbox.home.appendingPathComponent("Documents")
    try FileManager.default.createDirectory(at: keep, withIntermediateDirectories: true)

    for value in ["~", "~/", "~/..", sandbox.home.path] {
        let result = try await sandbox.uninstall(["--delete-data"], dataDirectory: value)
        #expect(result.status != 0, "\(value): \(result.output)")
        #expect(sandbox.exists(keep), "\(value) deleted the home folder")
        #expect(!sandbox.calls().contains { $0.hasPrefix("security") })
    }
}

@Test func uninstallGoesOnWhenARecallProcessHasAlreadyExited() async throws {
    let sandbox = try ScriptSandbox()
    defer { sandbox.remove() }
    #expect(try await sandbox.install().status == 0)
    try sandbox.addFakeTool(
        "pgrep",
        "#!/bin/sh\ncase \"$*\" in *MacOS/recall\\(*) echo 999999901 ;; esac\nexit 0\n"
    )

    let result = try await sandbox.uninstall(["--keep-data"])
    #expect(result.status == 0, "\(result.output)")
    #expect(result.output.contains("Stopping recall (pid 999999901)"))
    #expect(!sandbox.exists(sandbox.installedApp))
    #expect(!sandbox.exists(sandbox.link))
}

@Test func dryRunChangesNothing() async throws {
    let sandbox = try ScriptSandbox()
    defer { sandbox.remove() }
    #expect(try await sandbox.install().status == 0)
    try FileManager.default.createDirectory(at: sandbox.dataDir, withIntermediateDirectories: true)

    let result = try await sandbox.uninstall(["--delete-data", "--dry-run"])
    #expect(result.status == 0, "\(result.output)")
    #expect(sandbox.exists(sandbox.installedApp))
    #expect(sandbox.exists(sandbox.link))
    #expect(sandbox.exists(sandbox.dataDir))
    #expect(sandbox.calls() == ["recall permissions"], "only install.sh may have called anything")
    #expect(result.output.contains("would run: rm -rf \(sandbox.dataDir.path)"))
}

@Test func uninstallLeavesARecallLinkThatPointsElsewhere() async throws {
    let sandbox = try ScriptSandbox()
    defer { sandbox.remove() }
    try FileManager.default.createDirectory(at: sandbox.binDir, withIntermediateDirectories: true)
    try FileManager.default.createSymbolicLink(
        atPath: sandbox.link.path,
        withDestinationPath: "/usr/bin/true"
    )

    #expect(try await sandbox.uninstall(["--keep-data"]).status == 0)
    #expect(
        try FileManager.default.destinationOfSymbolicLink(atPath: sandbox.link.path)
            == "/usr/bin/true"
    )
}

@Test func uninstallHelpPrintsUsageNotCode() async throws {
    let sandbox = try ScriptSandbox()
    defer { sandbox.remove() }
    let result = try await sandbox.uninstall(["--help"])
    #expect(result.status == 0)
    #expect(result.output.hasPrefix("Removes Recall.app"))
    #expect(result.output.contains("--dry-run"))
    #expect(!result.output.contains("set -euo pipefail"))
    #expect(!result.output.contains("DEFAULT_SERVICE="))
}

@Test func aDryRunAsksNothingEvenInATerminal() async throws {
    let sandbox = try ScriptSandbox()
    defer { sandbox.remove() }
    #expect(try await sandbox.install().status == 0)
    try FileManager.default.createDirectory(at: sandbox.dataDir, withIntermediateDirectories: true)

    let result = try await sandbox.uninstall(["--dry-run"], inTerminal: true)
    #expect(result.status == 0, "\(result.output)")
    #expect(!result.output.contains("Type yes"))
    #expect(result.output.contains("Would ask whether to delete"))
    #expect(sandbox.exists(sandbox.installedApp))
    #expect(sandbox.exists(sandbox.dataDir))
    #expect(sandbox.calls() == ["recall permissions"], "only install.sh may have called anything")
}
