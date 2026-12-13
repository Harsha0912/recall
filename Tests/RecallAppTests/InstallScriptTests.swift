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

@Test func installRejectsVerificationBuildBeforeProbingOrReplacing() async throws {
    let sandbox = try ScriptSandbox()
    defer { sandbox.remove() }
    try PropertyListSerialization.data(
        fromPropertyList: ["RecallVerificationOnly": true],
        format: .binary,
        options: 0
    ).write(to: sandbox.fakeApp.appendingPathComponent("Contents/Info.plist"))
    try sandbox.addFakeTool("pgrep", "#!/bin/sh\necho probe >> \"$FAKE_CALL_LOG\"\nexit 1\n")
    let result = try await sandbox.install(["--force", "--allow-signature-downgrade"])
    #expect(result.status != 0)
    #expect(result.output.contains("verification-only"))
    #expect(sandbox.calls().isEmpty)
    #expect(!sandbox.exists(sandbox.installedApp))
}

@Test func installCopiesTheAppLinksTheCommandAndCanRunTwice() async throws {
    let sandbox = try ScriptSandbox()
    defer { sandbox.remove() }

    let first = try await sandbox.install()
    #expect(first.status == 0, "\(first.output)")
    #expect(sandbox.exists(sandbox.installedApp.appendingPathComponent("Contents/MacOS/recall")))
    let target = try FileManager.default.destinationOfSymbolicLink(atPath: sandbox.link.path)
    #expect(target == sandbox.installedApp.path + "/Contents/MacOS/recall")
    let warning = try #require(first.output.range(of: "WARNING"))
    let installing = try #require(first.output.range(of: "==> Installing"))
    #expect(warning.lowerBound < installing.lowerBound)
    #expect(first.output.contains("unsigned"))
    #expect(!first.output.contains("Your permissions stay"))
    #expect(first.output.contains("Add \(sandbox.binDir.path) to your PATH"))
    #expect(first.output.contains("fake recall permissions"))

    let second = try await sandbox.install()
    #expect(second.status == 0, "\(second.output)")
    #expect(!sandbox.exists(sandbox.prefix.appendingPathComponent("Recall.app.new")))
}

@Test(arguments: ["ad hoc", "unsigned"])
func installRequiresExplicitConsentToDowngradeASignedApp(kind: String) async throws {
    let sandbox = try ScriptSandbox()
    defer { sandbox.remove() }
    let signature = sandbox.fakeApp.appendingPathComponent("signature")
    try "Authority=Apple Development: Test".write(to: signature, atomically: true, encoding: .utf8)
    let first = try await sandbox.install()
    try #require(first.status == 0)
    #expect(!first.output.contains("WARNING"))

    if kind == "ad hoc" {
        try "Signature=adhoc".write(to: signature, atomically: true, encoding: .utf8)
    } else {
        try FileManager.default.removeItem(at: signature)
    }
    try sandbox.addFakeTool("pgrep", "#!/bin/sh\necho probe >> \"$FAKE_CALL_LOG\"\nexit 1\n")
    let refused = try await sandbox.install(["--force"])
    #expect(refused.status != 0)
    #expect(refused.output.contains(kind))
    #expect(refused.output.contains("--allow-signature-downgrade"))
    #expect(sandbox.calls() == ["recall permissions"])
    let installed = sandbox.installedApp.appendingPathComponent("signature")
    #expect(
        try String(contentsOf: installed, encoding: .utf8) == "Authority=Apple Development: Test"
    )

    let accepted = try await sandbox.install(["--allow-signature-downgrade"])
    #expect(accepted.status == 0, "\(accepted.output)")
    #expect(accepted.output.contains("WARNING"))
    #expect(sandbox.calls() == ["recall permissions", "probe", "recall permissions"])
}

@Test(arguments: [true, false])
func installStopsWhenTheSignatureCannotBeDetermined(incoming: Bool) async throws {
    let sandbox = try ScriptSandbox()
    defer { sandbox.remove() }
    try #require(try await sandbox.install().status == 0)
    let original = sandbox.installedApp.appendingPathComponent("original")
    try Data().write(to: original)
    let app = incoming ? sandbox.fakeApp : sandbox.installedApp
    try "unrecognized".write(
        to: app.appendingPathComponent("signature"),
        atomically: true,
        encoding: .utf8
    )
    let result = try await sandbox.install(["--force", "--allow-signature-downgrade"])
    #expect(result.status != 0)
    #expect(result.output.contains("could not determine"))
    #expect(sandbox.exists(original))
}

@Test(arguments: ["ditto", "ln"])
func failedInstallKeepsThePreviousApp(tool: String) async throws {
    let sandbox = try ScriptSandbox()
    defer { sandbox.remove() }
    try #require(try await sandbox.install().status == 0)
    let original = sandbox.installedApp.appendingPathComponent("original")
    try Data().write(to: original)
    try sandbox.addFakeTool(tool, "#!/bin/sh\nexit 1\n")
    let result = try await sandbox.install()
    #expect(result.status != 0)
    #expect(sandbox.exists(original))
    #expect(sandbox.exists(sandbox.link))
}

@Test(arguments: ["adhoc", "invalid"])
func installChecksTheStagedSignatureBeforeQuitting(change: String) async throws {
    let sandbox = try ScriptSandbox()
    defer { sandbox.remove() }
    let signature = sandbox.fakeApp.appendingPathComponent("signature")
    try "Authority=Apple Development: Test".write(to: signature, atomically: true, encoding: .utf8)
    try #require(try await sandbox.install().status == 0)
    let original = sandbox.installedApp.appendingPathComponent("original")
    try Data().write(to: original)
    try sandbox.addFakeTool(
        "ditto",
        """
        #!/bin/sh
        cp -R "$1" "$2" || exit 1
        if [ "\(change)" = "adhoc" ]; then
            echo Signature=adhoc > "$2/signature"
        else
            touch "$2/invalid"
        fi
        """
    )
    try sandbox.addFakeTool("pgrep", "#!/bin/sh\necho probe >> \"$FAKE_CALL_LOG\"\nexit 1\n")
    let result = try await sandbox.install(["--force"])
    #expect(result.status != 0)
    let reason = change == "adhoc" ? "--allow-signature-downgrade" : "signature verification failed"
    #expect(result.output.contains(reason))
    #expect(sandbox.exists(original))
    #expect(sandbox.calls() == ["recall permissions"])
}

@Test func failedInstallRemovesFreshAppAndKeepsExistingCommandLink() async throws {
    let sandbox = try ScriptSandbox()
    defer { sandbox.remove() }
    try FileManager.default.createDirectory(at: sandbox.binDir, withIntermediateDirectories: true)
    try FileManager.default.createSymbolicLink(
        atPath: sandbox.link.path,
        withDestinationPath: "other"
    )
    try sandbox.addFakeTool("ln", "#!/bin/sh\nexit 1\n")
    let result = try await sandbox.install()
    #expect(result.status != 0)
    #expect(!sandbox.exists(sandbox.installedApp))
    #expect(try FileManager.default.destinationOfSymbolicLink(atPath: sandbox.link.path) == "other")
}

@Test func failedInstallRestoresAndReopensTheRunningAppSymlink() async throws {
    let sandbox = try ScriptSandbox()
    defer { sandbox.remove() }
    try FileManager.default.createDirectory(at: sandbox.prefix, withIntermediateDirectories: true)
    let target = "../build/Recall.app"
    try FileManager.default.createSymbolicLink(
        atPath: sandbox.installedApp.path,
        withDestinationPath: target
    )
    try sandbox.addFakeTool("pgrep", "#!/bin/sh\necho 999999901\n")
    try sandbox.addFakeTool("ln", "#!/bin/sh\nexit 1\n")
    try sandbox.addFakeTool(
        "open",
        """
        #!/bin/sh
        [ -L "$2" ] && [ -d "$2" ] && echo restored >> "$FAKE_CALL_LOG"
        """
    )
    let result = try await sandbox.install(["--force"])
    #expect(result.status != 0)
    #expect(
        try FileManager.default.destinationOfSymbolicLink(atPath: sandbox.installedApp.path)
            == target
    )
    #expect(sandbox.calls() == ["osascript", "restored"])
}

@Test(arguments: ["install", "link"], [true, false])
func installReopensDespiteCleanupFailure(stage: String, failLink: Bool) async throws {
    let sandbox = try ScriptSandbox()
    defer { sandbox.remove() }
    try #require(try await sandbox.install().status == 0)
    let original = sandbox.installedApp.appendingPathComponent("original")
    try Data().write(to: original)
    try sandbox.addFakeTool("pgrep", "#!/bin/sh\necho 999999901\n")
    try sandbox.addFakeTool(
        "open",
        """
        #!/bin/sh
        [ -d "$2" ] || exit 1
        if [ -f "$2/original" ]; then
            echo original >> "$FAKE_CALL_LOG"
        else
            echo replacement >> "$FAKE_CALL_LOG"
        fi
        """
    )
    try sandbox.addFakeTool(
        "rm",
        """
        #!/bin/sh
        case "$*" in
            *.recall-\(stage).*) exit 19 ;;
        esac
        exec /bin/rm "$@"
        """
    )
    if failLink {
        try sandbox.addFakeTool("ln", "#!/bin/sh\nexit 17\n")
    }
    let result = try await sandbox.install(["--force"])
    #expect(result.status == (failLink ? 17 : 0))
    #expect(result.output.contains("warning: could not remove"))
    #expect(result.output.contains(".recall-\(stage)."))
    #expect(sandbox.exists(original) == failLink)
    let expected = failLink ? ["original"] : ["replacement", "recall permissions"]
    #expect(sandbox.calls() == ["recall permissions", "osascript"] + expected)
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
            "security delete-generic-password -s \(service) -a google-refresh-token",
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
