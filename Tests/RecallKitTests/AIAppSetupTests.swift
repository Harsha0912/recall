import Foundation
import Testing

@testable import RecallKit

private let patient: CodexPatience = {
    let start = DispatchTime.now()
    return CodexPatience(clock: { start })
}()

private func patience(adding seconds: Int, forEachRunIn root: URL) -> CodexPatience {
    let start = DispatchTime.now()
    let runs = root.appendingPathComponent("runs")
    return CodexPatience(clock: {
        start + .seconds(seconds * ((try? Data(contentsOf: runs))?.count ?? 0))
    })
}

private struct AIProfiles {
    let root: URL
    let desktop: URL
    let codex: URL
    let fake: URL
    let setup: AIAppSetup
    let date = Date(timeIntervalSince1970: 1_800_000_000)

    init(installed: Bool = true, patience: (URL) -> CodexPatience = { _ in patient }) throws {
        let root = FileManager.default.temporaryDirectory.resolvingSymlinksInPath()
            .appendingPathComponent(UUID().uuidString)
        try FileManager.default.createDirectory(at: root, withIntermediateDirectories: false)
        self.root = root
        desktop = root.appendingPathComponent("desktop.json")
        codex = root.appendingPathComponent("config.toml")
        let fake = root.appendingPathComponent("fake")
        self.fake = fake
        let time = date
        setup = AIAppSetup(
            recall: URL(fileURLWithPath: "/Applications/Test Recall/recall"),
            dataDirectory: root,
            claudeConfig: desktop,
            codexConfig: codex,
            implicitDirectory: { root },
            installed: { _ in installed ? fake : nil },
            now: { time },
            patience: patience(root)
        )
        try writeCLI()
    }

    var relocated: AIAppSetup {
        AIAppSetup(
            recall: URL(fileURLWithPath: "/B/recall"),
            dataDirectory: root,
            claudeConfig: desktop,
            codexConfig: codex,
            installed: { [fake] _ in fake },
            now: { [date] in date },
            patience: patient
        )
    }

    func setup(_ patience: CodexPatience) -> AIAppSetup {
        AIAppSetup(
            recall: URL(fileURLWithPath: "/Applications/Test Recall/recall"),
            dataDirectory: root,
            claudeConfig: desktop,
            codexConfig: codex,
            implicitDirectory: { [root] in root },
            installed: { [fake] _ in fake },
            now: { [date] in date },
            patience: patience
        )
    }

    func countRuns(before: String = "", after: String = "") throws {
        try Data().write(to: root.appendingPathComponent("runs"))
        let script = try String(contentsOf: fake, encoding: .utf8)
        try writeCLI(
            "runs='\(root.path)/runs'\n\(before)\nprintf x >>\"$runs\"\n\(after)\n\(script)"
        )
    }

    func cleanup() { try? FileManager.default.removeItem(at: root) }

    func writeCLI(
        _ script: String = """
        set -eu
        test "$1" = mcp
        test . -ef "$CODEX_HOME"
        if [ "$2" = add ]; then
            test "$HOME" = "$CODEX_HOME"
            test ! -e config.toml
            test "$3" = recall
            test "$4" = --
            test "$6" = mcp
            test "$7" = --data-dir
            test "$9" = --registration
            printf '[mcp_servers.recall]\\ncommand = "%s"\\nargs = ["mcp","--data-dir","%s","--registration","%s"]\\n' "$5" "$8" "${10}" >config.toml
        elif [ "$2" = list ] && [ "$3" = --json ]; then
            if [ -e override ]; then
                cat override
            elif grep -q 'mcp_servers.recall' config.toml; then
                if [ -e edited-profile ]; then mv edited-profile config.toml; fi
                if [ -e competing-owner ] && grep -q '/B/recall' config.toml; then
                    mv competing-owner mcp-codex.json
                fi
                if [ -e restore-moved ] && grep -q '/B/recall' config.toml; then
                    mv restore-moved config.toml
                fi
                if [ -e reject ]; then exit 3; fi
                if [ -e reject-moved ] && grep -q '/B/recall' config.toml; then exit 3; fi
                args=$(sed -n 's/^args = //p' config.toml)
                command=$(sed -n '/^\\[mcp_servers.recall]/,/^args/s/^command = //p' config.toml)
                printf '[{"name":"recall","enabled":true,"transport":{"type":"stdio","command":%s,"args":%s}}]' "$command" "$args"
            else
                echo '[]'
            fi
        else
            exit 4
        fi
        """
    ) throws {
        try ("#!/bin/sh\n" + script).write(to: fake, atomically: true, encoding: .utf8)
        try FileManager.default.setAttributes([.posixPermissions: 0o700], ofItemAtPath: fake.path)
    }
}

@Test(arguments: AIApp.allCases)
func aiSetupRequiresInstallation(_ app: AIApp) async throws {
    let f = try AIProfiles(installed: false)
    defer { f.cleanup() }
    #expect(try await f.setup.connect(app) == .notInstalled)
    #expect(!FileManager.default.fileExists(atPath: f.desktop.path))
    #expect(!FileManager.default.fileExists(atPath: f.codex.path))
}

@Test(arguments: AIApp.allCases)
func aiSetupVerifiesOnlyCurrentClientAndRegistration(_ app: AIApp) async throws {
    let f = try AIProfiles()
    defer { f.cleanup() }
    let url = app == .claudeDesktop ? f.desktop : f.codex
    let client = app == .codex ? "codex-mcp-client" : "claude-ai"
    let other = app == .codex ? "claude-ai" : "codex-mcp-client"
    #expect(await f.setup.status(app) == .available)
    #expect(try await f.setup.connect(app) == .registered)
    let bytes = try Data(contentsOf: url)
    #expect(try await f.setup.connect(app) == .registered)
    #expect(try Data(contentsOf: url) == bytes)
    let owner = f.root.appendingPathComponent("mcp-\(app.rawValue).json")
    let id = try JSONDecoder().decode(UUID.self, from: Data(contentsOf: owner))
    #expect(String(decoding: bytes, as: UTF8.self).contains(id.uuidString))
    try AIApp.recordInitialization(registration: id, client: other, in: f.root, at: f.date)
    try AIApp.recordInitialization(registration: id, client: "claude-code", in: f.root, at: f.date)
    #expect(await f.setup.status(app) == .registered)
    try AIApp.recordInitialization(
        registration: id,
        client: client,
        in: f.root,
        at: f.date.addingTimeInterval(-301)
    )
    #expect(await f.setup.status(app) == .registered)
    try AIApp.recordInitialization(registration: id, client: client, in: f.root, at: f.date)
    #expect(await f.setup.status(app) == .connected)
    #expect(try await f.setup.disconnect(app) == .available)
    #expect(try await f.setup.disconnect(app) == .available)
    #expect(try await f.setup.connect(app) == .registered)
    try AIApp.recordInitialization(registration: id, client: client, in: f.root, at: f.date)
    #expect(await f.setup.status(app) == .registered)
}

@Test(arguments: AIApp.allCases, [1, 60, 299, 300, 301])
func aiSetupReconnectsAfterRecallMoves(_ app: AIApp, age: Int) async throws {
    let f = try AIProfiles()
    defer { f.cleanup() }
    let url = app == .claudeDesktop ? f.desktop : f.codex
    let old = "/Applications/Test Recall/recall"
    #expect(try await f.setup.connect(app) == .registered)
    let owner = f.root.appendingPathComponent("mcp-\(app.rawValue).json")
    let id = try JSONDecoder().decode(UUID.self, from: Data(contentsOf: owner))
    let client = app == .codex ? "codex-mcp-client" : "claude-ai"
    try AIApp.recordInitialization(
        registration: id,
        client: client,
        in: f.root,
        at: f.date.addingTimeInterval(-Double(age))
    )
    #expect(await f.setup.status(app) == (age <= 300 ? .connected : .registered))
    let moved = f.relocated
    let now = f.date
    #expect(await moved.status(app) == .available)
    #expect(try await moved.connect(app) == .registered)
    let text = try String(contentsOf: url, encoding: .utf8)
        .replacingOccurrences(of: "\\/", with: "/")
    #expect(text.contains("/B/recall"))
    #expect(!text.contains(old))
    #expect(await moved.status(app) == .registered)
    let replacement = try JSONDecoder().decode(UUID.self, from: Data(contentsOf: owner))
    #expect(replacement != id)
    #expect(text.contains(replacement.uuidString))
    try AIApp.recordInitialization(registration: id, client: client, in: f.root, at: now)
    #expect(await moved.status(app) == .registered)
    try AIApp.recordInitialization(registration: replacement, client: client, in: f.root, at: now)
    #expect(await moved.status(app) == .connected)
    #expect(try await moved.disconnect(app) == .available)
    let after = try String(contentsOf: url, encoding: .utf8)
    #expect(!after.contains("recall"))
}

@Test(arguments: AIApp.allCases)
func aiSetupCancelledMoveKeepsOriginalConnection(_ app: AIApp) async throws {
    let f = try AIProfiles()
    defer { f.cleanup() }
    #expect(try await f.setup.connect(app) == .registered)
    let url = app == .codex ? f.codex : f.desktop
    let original = try Data(contentsOf: url)
    let owner = f.root.appendingPathComponent("mcp-\(app.rawValue).json")
    let id = try JSONDecoder().decode(UUID.self, from: Data(contentsOf: owner))
    let client = app == .codex ? "codex-mcp-client" : "claude-ai"
    try AIApp.recordInitialization(registration: id, client: client, in: f.root, at: f.date)
    let moved = f.relocated
    let task = Task {
        withUnsafeCurrentTask { $0?.cancel() }
        return try await moved.connect(app)
    }
    await #expect(throws: CancellationError.self) { try await task.value }
    #expect(try Data(contentsOf: url) == original)
    #expect(await f.setup.status(app) == .connected)
    #expect(await moved.status(app) == .available)
}

@Test(arguments: ["reject-moved", "restore-moved"])
func codexFailedMoveRestoresOriginalConnection(interruption: String) async throws {
    let f = try AIProfiles()
    defer { f.cleanup() }
    #expect(try await f.setup.connect(.codex) == .registered)
    let original = try Data(contentsOf: f.codex)
    let owner = f.root.appendingPathComponent("mcp-codex.json")
    let id = try JSONDecoder().decode(UUID.self, from: Data(contentsOf: owner))
    try AIApp.recordInitialization(registration: id, client: "codex", in: f.root, at: f.date)
    let marker = f.root.appendingPathComponent(interruption)
    try original.write(to: marker)
    let moved = f.relocated
    await #expect(throws: AISetupError.changed) { try await moved.connect(.codex) }
    if interruption == "restore-moved" {
        #expect(!FileManager.default.fileExists(atPath: marker.path))
    }
    #expect(try Data(contentsOf: f.codex) == original)
    #expect(try JSONDecoder().decode(UUID.self, from: Data(contentsOf: owner)) == id)
    #expect(await f.setup.status(.codex) == .connected)
    #expect(await moved.status(.codex) == .available)
}

@Test func desktopSetupPreservesPreferencesAndEditedServers() async throws {
    let f = try AIProfiles()
    defer { f.cleanup() }
    let initial =
        #"{"prefs":{"emoji":"☕","arr":[true,null,2]},"mcpServers":{"custom":{"command":"other"}}}"#
    try Data(initial.utf8).write(to: f.desktop)
    #expect(try await f.setup.connect(.claudeDesktop) == .registered)
    #expect(try await f.setup.disconnect(.claudeDesktop) == .available)
    let restored =
        try JSONSerialization.jsonObject(with: Data(contentsOf: f.desktop)) as? NSDictionary
    #expect(
        restored == (try JSONSerialization.jsonObject(with: Data(initial.utf8)) as? NSDictionary)
    )
    #expect(try await f.setup.connect(.claudeDesktop) == .registered)
    let edited = try String(contentsOf: f.desktop, encoding: .utf8)
        .replacingOccurrences(of: #""args""#, with: #""disabled":true,"args""#)
    try Data(edited.utf8).write(to: f.desktop)
    #expect(try await f.setup.disconnect(.claudeDesktop) == .conflict)
    #expect(try Data(contentsOf: f.desktop) == Data(edited.utf8))
}

@Test(arguments: [
    "bad", "[]", #"{"mcpServers":[]}"#, #"{"mcpServers":{},"mcpServers":{}}"#, #"{"a":1,}"#,
])
func desktopSetupRejectsMalformedProfiles(_ raw: String) async throws {
    let f = try AIProfiles()
    defer { f.cleanup() }
    try Data(raw.utf8).write(to: f.desktop)
    #expect(await f.setup.status(.claudeDesktop) == .unavailable)
    await #expect(throws: AISetupError.self) { try await f.setup.connect(.claudeDesktop) }
    #expect(try Data(contentsOf: f.desktop) == Data(raw.utf8))
}

@Test(arguments: AIApp.allCases)
func aiSetupPreservesPreexistingEntries(_ app: AIApp) async throws {
    let f = try AIProfiles()
    defer { f.cleanup() }
    let entry =
        #"{"command":"/Applications/Test Recall/recall","args":["mcp","--data-dir","\#(f.root.path)"]}"#
    let desktop = #"{"mcpServers":{"recall":\#(entry)}}"#
    try Data(desktop.utf8).write(to: f.desktop)
    let override = f.root.appendingPathComponent("override")
    let list =
        #"[{"name":"recall","enabled":true,"transport":{"type":"stdio",\#(entry.dropFirst())}]"#
    try Data(list.utf8).write(to: override)
    let original = Data("model = \"local\"\n".utf8)
    try original.write(to: f.codex)
    #expect(try await f.setup.connect(app) == .unmanaged)
    #expect(try await f.setup.disconnect(app) == .unmanaged)
    #expect(try Data(contentsOf: f.desktop) == Data(desktop.utf8))
    #expect(try Data(contentsOf: f.codex) == original)
}

@Test(arguments: AIApp.allCases)
func aiSetupRejectsLinkedFiles(_ app: AIApp) async throws {
    let f = try AIProfiles()
    defer { f.cleanup() }
    let url = app == .codex ? f.codex : f.desktop
    let other = f.root.appendingPathComponent("other")
    try Data("{}".utf8).write(to: other)
    try FileManager.default.createSymbolicLink(at: url, withDestinationURL: other)
    #expect(await f.setup.status(app) == .unavailable)
    try FileManager.default.removeItem(at: url)
    try FileManager.default.linkItem(at: other, to: url)
    #expect(await f.setup.status(app) == .unavailable)
    #expect(try Data(contentsOf: other) == Data("{}".utf8))
}

@Test func codexRetainsUnrelatedTOMLAndRollsBackFailedVerification() async throws {
    let f = try AIProfiles()
    defer { f.cleanup() }
    let original = Data("model = \"local\"\n[mcp_servers.custom]\ncommand = \"other\"".utf8)
    try original.write(to: f.codex)
    let reject = f.root.appendingPathComponent("reject")
    try Data().write(to: reject)
    await #expect(throws: AISetupError.self) { try await f.setup.connect(.codex) }
    #expect(try Data(contentsOf: f.codex) == original)
    try FileManager.default.removeItem(at: reject)
    #expect(try await f.setup.connect(.codex) == .registered)
    #expect(try await f.setup.disconnect(.codex) == .available)
    #expect(try Data(contentsOf: f.codex) == original)
    #expect(try await f.setup.connect(.codex) == .registered)
    let edited = try Data(contentsOf: f.codex) + Data("enabled = false\n".utf8)
    try edited.write(to: f.codex)
    #expect(try await f.setup.disconnect(.codex) == .conflict)
    #expect(try Data(contentsOf: f.codex) == edited)
}

@Test(arguments: [
    "invalid",
    #"[{"name":"recall","enabled":false,"transport":{"type":"stdio"}}]"#,
    #"[{"name":"recall","enabled":true,"transport":{"type":"streamable_http"}}]"#,
])
func aiSetupNeverOverwritesConflictingCodexProfiles(_ listing: String) async throws {
    let f = try AIProfiles()
    defer { f.cleanup() }
    let original = Data("[mcp_servers.recall]\nenabled = false\n".utf8)
    try original.write(to: f.codex)
    try Data(listing.utf8).write(to: f.root.appendingPathComponent("override"))
    let state = await f.setup.status(.codex)
    #expect(state == (listing == "invalid" ? .unavailable : .conflict))
    _ = try? await f.setup.connect(.codex)
    _ = try? await f.setup.disconnect(.codex)
    #expect(try Data(contentsOf: f.codex) == original)
}

@Test func aiSetupCancelsBeforeMutatingProfiles() async throws {
    let f = try AIProfiles()
    defer { f.cleanup() }
    let task = Task {
        withUnsafeCurrentTask { $0?.cancel() }
        return try await f.setup.connect(.claudeDesktop)
    }
    await #expect(throws: CancellationError.self) { try await task.value }
    #expect(!FileManager.default.fileExists(atPath: f.desktop.path))
}

@Test func codexMovePreservesConcurrentPreferenceAndOriginalOwner() async throws {
    let f = try AIProfiles()
    defer { f.cleanup() }
    #expect(try await f.setup.connect(.codex) == .registered)
    let owner = f.root.appendingPathComponent("mcp-codex.json")
    let saved = try Data(contentsOf: owner)
    let id = try JSONDecoder().decode(UUID.self, from: saved)
    try AIApp.recordInitialization(registration: id, client: "codex", in: f.root, at: f.date)
    let edited = try Data("model = \"local\"\n".utf8) + Data(contentsOf: f.codex)
    try edited.write(to: f.root.appendingPathComponent("edited-profile"))
    let moved = f.relocated
    await #expect(throws: AISetupError.changed) { try await moved.connect(.codex) }
    #expect(try Data(contentsOf: f.codex) == edited)
    #expect(try Data(contentsOf: owner) == saved)
    #expect(await f.setup.status(.codex) == .connected)
    #expect(await moved.status(.codex) == .available)
}

@Test func codexMoveRejectsCompetingOwnerDuringVerification() async throws {
    let f = try AIProfiles()
    defer { f.cleanup() }
    #expect(try await f.setup.connect(.codex) == .registered)
    let original = try Data(contentsOf: f.codex)
    let competing = try JSONEncoder().encode(UUID())
    try competing.write(to: f.root.appendingPathComponent("competing-owner"))
    let moved = f.relocated
    await #expect(throws: AISetupError.changed) { try await moved.connect(.codex) }
    #expect(try Data(contentsOf: f.codex) == original)
    #expect(try Data(contentsOf: f.root.appendingPathComponent("mcp-codex.json")) == competing)
}

@Test func aiSetupRetainsAConcurrentEdit() async throws {
    let f = try AIProfiles()
    defer { f.cleanup() }
    try Data("original".utf8).write(to: f.codex)
    try f.writeCLI(
        """
        if [ "$2" = list ]; then
            printf edited >config.toml
            echo '[]'
        else
            printf '[mcp_servers.recall]\\n' >config.toml
        fi
        """
    )
    await #expect(throws: AISetupError.self) { try await f.setup.connect(.codex) }
    #expect(try Data(contentsOf: f.codex) == Data("edited".utf8))
}

@Test func disconnectKeepsAppendedCodexTableAfterUnterminatedComment() async throws {
    let f = try AIProfiles()
    defer { f.cleanup() }
    let prefix = Data("# no final newline".utf8)
    let suffix = Data("[mcp_servers.other]\ncommand = \"other\"\n".utf8)
    try prefix.write(to: f.codex)
    #expect(try await f.setup.connect(.codex) == .registered)
    try (Data(contentsOf: f.codex) + suffix).write(to: f.codex)
    #expect(try await f.setup.disconnect(.codex) == .available)
    #expect(try Data(contentsOf: f.codex) == prefix + Data([10]) + suffix)
}

@Test func detectionDoesNotLaunchTheCodexCLI() async throws {
    let f = try AIProfiles()
    defer { f.cleanup() }
    let marker = f.root.appendingPathComponent("invoked")
    try f.writeCLI(
        """
        touch invoked
        test "$PATH" = /usr/bin:/bin:/opt/homebrew/bin:/usr/local/bin || exit 1
        test -z "$RECALL_DATA_DIR" || exit 1
        echo '[]'
        """
    )
    #expect(await f.setup.detect(.codex) == .detected)
    #expect(await f.setup.status(.claudeDesktop) == .available)
    #expect(!FileManager.default.fileExists(atPath: marker.path))
    #expect(await f.setup.status(.codex) == .available)
    #expect(FileManager.default.fileExists(atPath: marker.path))
}

@Test func rollbackRefusesToDeleteADirectoryOrItsContents() throws {
    let f = try AIProfiles()
    defer { f.cleanup() }
    let file = ProfileFile(url: f.desktop)
    let original = Data("{}".utf8)
    try file.replace(nil, with: original)
    try file.replace(original, with: nil)
    #expect(!FileManager.default.fileExists(atPath: f.desktop.path))
    try FileManager.default.createDirectory(at: f.desktop, withIntermediateDirectories: false)
    let child = f.desktop.appendingPathComponent("preserve")
    try original.write(to: child)
    #expect(throws: AISetupError.self) { try file.replace(original, with: nil) }
    #expect(try Data(contentsOf: child) == original)
}

@Test func codexDetectionRequiresAnExecutableWithinTheTrustedRoot() throws {
    let f = try AIProfiles()
    defer { f.cleanup() }
    let trusted = f.root.appendingPathComponent("trusted")
    let bin = trusted.appendingPathComponent("bin")
    let candidate = bin.appendingPathComponent("codex")
    let files = FileManager.default
    try files.createDirectory(at: bin, withIntermediateDirectories: true)
    try files.createSymbolicLink(at: candidate, withDestinationURL: f.fake)
    #expect(CodexProfile.executable(in: [trusted]) == nil)
    try files.removeItem(at: candidate)
    let target = trusted.appendingPathComponent("tool")
    try files.copyItem(at: f.fake, to: target)
    try files.createSymbolicLink(at: candidate, withDestinationURL: target)
    #expect(CodexProfile.executable(in: [trusted])?.path == target.path)
    try files.setAttributes([.posixPermissions: 0o777], ofItemAtPath: target.path)
    #expect(CodexProfile.executable(in: [trusted]) == nil)
}

@Test func codexRejectsInvalidUTF8BeforeEditing() async throws {
    let f = try AIProfiles()
    defer { f.cleanup() }
    let bad = Data([0x23, 0xFF])
    try bad.write(to: f.codex)
    await #expect(throws: AISetupError.self) { try await f.setup.connect(.codex) }
    #expect(try Data(contentsOf: f.codex) == bad)
}

@Test func codexTimeoutLeavesTheProfileUntouched() async throws {
    let f = try AIProfiles(patience: { patience(adding: 31, forEachRunIn: $0) })
    defer { f.cleanup() }
    try f.writeCLI(
        """
        : > started
        echo '[{"name":"recall","enabled":false,"transport":{"type":"stdio"}}]'
        exec /bin/sleep 30
        """
    )
    try f.countRuns(before: ": >started")
    await #expect(throws: AISetupError.slow) { try await f.setup.connect(.codex) }
    #expect(FileManager.default.fileExists(atPath: f.root.appendingPathComponent("started").path))
    #expect(!FileManager.default.fileExists(atPath: f.codex.path))
    await #expect(throws: AISetupError.slow) { try await f.setup.check(.codex) }
    #expect(!FileManager.default.fileExists(atPath: f.codex.path))
}

@Test func aSlowCodexThatAnswersInTimeIsBelieved() async throws {
    let f = try AIProfiles(patience: { patience(adding: 29, forEachRunIn: $0) })
    defer { f.cleanup() }
    try f.countRuns(after: "/bin/sleep 1")
    #expect(try await f.setup.check(.codex) == .available)
}

private let hangsAfterWriting = """
    if [ "$(/usr/bin/wc -c <"$runs")" -ge 2 ]; then
        for name in config.toml mcp-codex.json; do
            if [ -e "edited-$name" ]; then mv "edited-$name" "$name"; fi
        done
        : >"$runs-hanging"
        printf x >>"$runs"
        exec /bin/sleep 600
    fi
    """

private struct SavedSetup: Equatable {
    var config: Data?
    var owner: Data?

    init(_ f: AIProfiles) {
        config = try? Data(contentsOf: f.codex)
        owner = try? Data(contentsOf: f.root.appendingPathComponent("mcp-codex.json"))
    }
}

@Test(arguments: [true, false])
func codexThatHangsAfterTheFileWasWrittenChangesNothing(connecting: Bool) async throws {
    let f = try AIProfiles()
    defer { f.cleanup() }
    try Data("model = \"local\"\n".utf8).write(to: f.codex)
    if !connecting { #expect(try await f.setup.connect(.codex) == .registered) }
    let before = SavedSetup(f)
    let script = try Data(contentsOf: f.fake)
    try f.countRuns(before: hangsAfterWriting)
    let slow = f.setup(patience(adding: 25, forEachRunIn: f.root))
    await #expect(throws: AISetupError.undone) {
        try await connecting ? slow.connect(.codex) : slow.disconnect(.codex)
    }
    #expect(FileManager.default.fileExists(atPath: f.root.path + "/runs-hanging"))
    #expect(SavedSetup(f) == before)
    try script.write(to: f.fake)
    #expect(await f.setup.status(.codex) == (connecting ? .available : .registered))
}

@Test(arguments: [true, false])
func cancellingAfterTheFileWasWrittenChangesNothing(connecting: Bool) async throws {
    let f = try AIProfiles()
    defer { f.cleanup() }
    try Data("model = \"local\"\n".utf8).write(to: f.codex)
    if !connecting { #expect(try await f.setup.connect(.codex) == .registered) }
    let before = SavedSetup(f)
    let script = try Data(contentsOf: f.fake)
    try f.countRuns(before: hangsAfterWriting)
    let task = Task {
        try await connecting ? f.setup.connect(.codex) : f.setup.disconnect(.codex)
    }
    try await waitFor { FileManager.default.fileExists(atPath: f.root.path + "/runs-hanging") }
    #expect(SavedSetup(f) != before)
    task.cancel()
    await #expect(throws: CancellationError.self) { try await task.value }
    #expect(SavedSetup(f) == before)
    try script.write(to: f.fake)
    #expect(await f.setup.status(.codex) == (connecting ? .available : .registered))
}

@Test(arguments: ["config.toml", "mcp-codex.json"], [true, false])
func anEditDuringTheWaitIsKeptAndNeverCalledUnchanged(name: String, cancelled: Bool) async throws {
    let f = try AIProfiles()
    defer { f.cleanup() }
    try Data("model = \"local\"\n".utf8).write(to: f.codex)
    let edit = name == "config.toml" ? Data("edited".utf8) : try JSONEncoder().encode(UUID())
    try edit.write(to: f.root.appendingPathComponent("edited-" + name))
    try f.countRuns(before: hangsAfterWriting)
    let setup = cancelled ? f.setup : f.setup(patience(adding: 25, forEachRunIn: f.root))
    let task = Task { try await setup.connect(.codex) }
    if cancelled {
        try await waitFor { FileManager.default.fileExists(atPath: f.root.path + "/runs-hanging") }
        task.cancel()
    }
    await #expect(throws: AISetupError.changed) { try await task.value }
    #expect(FileManager.default.fileExists(atPath: f.root.path + "/runs-hanging"))
    #expect(try Data(contentsOf: f.root.appendingPathComponent(name)) == edit)
}

@Test func aLinkPutInPlaceDuringTheWaitIsNeverFollowed() async throws {
    let f = try AIProfiles()
    defer { f.cleanup() }
    try Data("model = \"local\"\n".utf8).write(to: f.codex)
    let other = f.root.appendingPathComponent("other")
    try Data("other".utf8).write(to: other)
    try FileManager.default.createSymbolicLink(
        at: f.root.appendingPathComponent("edited-config.toml"),
        withDestinationURL: other
    )
    try f.countRuns(before: hangsAfterWriting)
    let slow = f.setup(patience(adding: 25, forEachRunIn: f.root))
    await #expect(throws: AISetupError.changed) { try await slow.connect(.codex) }
    #expect(FileManager.default.fileExists(atPath: f.root.path + "/runs-hanging"))
    #expect(try Data(contentsOf: other) == Data("other".utf8))
    #expect(
        try FileManager.default.destinationOfSymbolicLink(atPath: f.codex.path) == other.path
    )
}

@Test func onlyASlowCodexIsCalledSlow() async throws {
    let f = try AIProfiles()
    defer { f.cleanup() }
    try f.writeCLI("exit 3")
    await #expect(throws: AISetupError.unsafe) { try await f.setup.connect(.codex) }
    #expect(try await f.setup.check(.codex) == .unavailable)
    try f.writeCLI("echo '[]'")
    let other = f.root.appendingPathComponent("other")
    try Data().write(to: other)
    try FileManager.default.createSymbolicLink(at: f.codex, withDestinationURL: other)
    await #expect(throws: AISetupError.unsafe) { try await f.setup.connect(.codex) }
    #expect(try await f.setup.check(.codex) == .unavailable)
    #expect(try Data(contentsOf: other).isEmpty)
}

@Test func codexCancellationLeavesTheProfileUntouched() async throws {
    let f = try AIProfiles()
    defer { f.cleanup() }
    let marker = f.root.appendingPathComponent("started")
    try f.writeCLI(": > started\nexec /bin/sleep 30")
    let directory = open(f.root.path, O_EVTONLY)
    try #require(directory >= 0)
    let watcher = DispatchSource.makeFileSystemObjectSource(
        fileDescriptor: directory,
        eventMask: .write,
        queue: .global(qos: .userInitiated)
    )
    let (ready, signal) = AsyncStream.makeStream(of: Void.self)
    let task = Task {
        var events = ready.makeAsyncIterator()
        _ = await events.next()
        return try await f.setup.connect(.codex)
    }
    watcher.setRegistrationHandler { signal.finish() }
    watcher.setEventHandler {
        if FileManager.default.fileExists(atPath: marker.path) { task.cancel() }
    }
    watcher.setCancelHandler { close(directory) }
    watcher.activate()
    defer { watcher.cancel() }
    await #expect(throws: CancellationError.self) { try await task.value }
    #expect(FileManager.default.fileExists(atPath: marker.path))
    #expect(!FileManager.default.fileExists(atPath: f.codex.path))
}

@Test func codexManualDefaultPreservesToolApprovalsAndNeverClaimsOwnership() async throws {
    let f = try AIProfiles()
    defer { f.cleanup() }
    let original = Data(
        """
        model = "local"
        [mcp_servers.recall]
        command = "/Applications/Test Recall/recall"
        args = ["mcp"]
        [mcp_servers.recall.tools.search]
        approval_mode = "prompt"
        [mcp_servers.other]
        command = "other"
        """.utf8
    )
    try original.write(to: f.codex)
    let owner = f.root.appendingPathComponent("mcp-codex.json")
    #expect(await f.setup.status(.codex) == .unmanaged)
    #expect(try await f.setup.connect(.codex) == .unmanaged)
    #expect(try await f.setup.disconnect(.codex) == .unmanaged)
    #expect(try Data(contentsOf: f.codex) == original)
    #expect(!FileManager.default.fileExists(atPath: owner.path))

    let id = UUID()
    let saved = try JSONEncoder().encode(id)
    try saved.write(to: owner)
    try AIApp.recordInitialization(
        registration: id,
        client: "codex-mcp-client",
        in: f.root,
        at: f.date
    )
    #expect(await f.setup.status(.codex) == .conflict)
    #expect(try await f.setup.disconnect(.codex) == .conflict)
    #expect(try Data(contentsOf: owner) == saved)
    #expect(try Data(contentsOf: f.codex) == original)
}

@Test(arguments: [false, true])
func codexMovePreservesUserToolApprovals(managed: Bool) async throws {
    let f = try AIProfiles()
    defer { f.cleanup() }
    let owner = f.root.appendingPathComponent("mcp-codex.json")
    let saved: Data?
    var original: Data
    if managed {
        #expect(try await f.setup.connect(.codex) == .registered)
        saved = try Data(contentsOf: owner)
        original = try Data(contentsOf: f.codex)
    } else {
        saved = nil
        original = Data(
            """
            [mcp_servers.recall]
            command = "/Applications/Test Recall/recall"
            args = ["mcp"]
            """.utf8
        )
    }
    original += Data(
        """

        [mcp_servers.recall.tools.search]
        approval_mode = "prompt"
        [mcp_servers.recall.tools.get_timeline]
        approval_mode = "prompt"
        """.utf8
    )
    try original.write(to: f.codex)
    let root = f.root
    let fake = f.fake
    let moved = AIAppSetup(
        recall: root.appendingPathComponent("moved/recall"),
        dataDirectory: root,
        claudeConfig: f.desktop,
        codexConfig: f.codex,
        implicitDirectory: { root },
        installed: { _ in fake },
        patience: patient
    )
    func checkProfile() throws {
        #expect(try Data(contentsOf: f.codex) == original)
        if let saved {
            #expect(try Data(contentsOf: owner) == saved)
        } else {
            #expect(!FileManager.default.fileExists(atPath: owner.path))
        }
    }
    let task = Task {
        withUnsafeCurrentTask { $0?.cancel() }
        return try await moved.connect(.codex)
    }
    await #expect(throws: CancellationError.self) { try await task.value }
    try checkProfile()
    #expect(await moved.status(.codex) == .conflict)
    #expect(try await moved.connect(.codex) == .conflict)
    try checkProfile()
    #expect(try await moved.disconnect(.codex) == .conflict)
    try checkProfile()
}

@Test func codexManualDefaultRequiresUnambiguousLaunch() async throws {
    let f = try AIProfiles()
    defer { f.cleanup() }
    let raw = Data("model = \"local\"\n".utf8)
    try raw.write(to: f.codex)
    let override = f.root.appendingPathComponent("override")
    let transport: [String: Any] = [
        "type": "stdio", "command": "/Applications/Test Recall/recall", "args": ["mcp"],
        "env": NSNull(), "env_vars": [], "cwd": NSNull(),
    ]
    func listing(_ changes: [String: Any], duplicate: Bool = false) throws {
        let entry: [String: Any] = [
            "name": "recall", "enabled": true,
            "transport": transport.merging(changes) { _, new in new },
        ]
        try JSONSerialization.data(withJSONObject: duplicate ? [entry, entry] : [entry]).write(
            to: override
        )
    }
    try listing([:])
    #expect(await f.setup.status(.codex) == .unmanaged)
    let root = f.root
    let fake = f.fake
    let custom = AIAppSetup(
        recall: URL(fileURLWithPath: "/Applications/Test Recall/recall"),
        dataDirectory: root.appendingPathComponent("custom"),
        claudeConfig: f.desktop,
        codexConfig: f.codex,
        implicitDirectory: { root },
        installed: { _ in fake },
        patience: patient
    )
    #expect(try await custom.connect(.codex) == .conflict)
    try listing([:], duplicate: true)
    #expect(await f.setup.status(.codex) == .conflict)
    for changes in [
        ["command": "recall"], ["command": "/Other/recall"],
        ["args": ["mcp", "--registration", UUID().uuidString]],
        ["args": ["mcp", "--data-dir", "other"]],
        ["env": ["RECALL_DATA_DIR": "other"]], ["env": ["HOME": "other"]],
        ["env_vars": ["RECALL_DATA_DIR"]], ["cwd": "other"],
        ["env": false], ["envVars": ["HOME"]], ["url": "other"],
    ] as [[String: Any]] {
        try listing(changes)
        #expect(try await f.setup.connect(.codex) == .conflict)
    }
    #expect(try Data(contentsOf: f.codex) == raw)
    #expect(
        !FileManager.default.fileExists(atPath: root.appendingPathComponent("mcp-codex.json").path)
    )
}

@Test func codexRetargetedManualProfileCannotReuseAnEarlierHandshake() async throws {
    let f = try AIProfiles()
    defer { f.cleanup() }
    let owner = f.root.appendingPathComponent("mcp-codex.json")
    let receipt = f.root.appendingPathComponent("mcp-codex-initialized.json")
    #expect(try await f.setup.connect(.codex) == .registered)
    let id = try JSONDecoder().decode(UUID.self, from: Data(contentsOf: owner))
    try AIApp.recordInitialization(
        registration: id,
        client: "codex-mcp-client",
        in: f.root,
        at: f.date
    )
    #expect(await f.setup.status(.codex) == .connected)
    let oldReceipt = try Data(contentsOf: receipt)
    #expect(try await f.setup.disconnect(.codex) == .available)

    let root = f.root
    let moved = AIAppSetup(
        recall: root.appendingPathComponent("moved/recall"),
        dataDirectory: root,
        claudeConfig: f.desktop,
        codexConfig: f.codex,
        implicitDirectory: { root },
        installed: { [fake = f.fake] _ in fake },
        now: { [date = f.date] in date },
        patience: patient
    )
    func manual(_ command: String) -> Data {
        Data(
            """
            model = "local"
            [mcp_servers.recall]
            command = "\(command)"
            args = ["mcp"]
            [mcp_servers.recall.tools.search]
            approval_mode = "prompt"
            [mcp_servers.recall.tools.get_timeline]
            approval_mode = "prompt"
            [mcp_servers.other]
            command = "other"
            """.utf8
        )
    }
    let original = manual("/Applications/Test Recall/recall")
    try original.write(to: f.codex)
    #expect(await f.setup.status(.codex) == .unmanaged)
    #expect(try await moved.connect(.codex) == .conflict)
    #expect(try Data(contentsOf: f.codex) == original)

    let retargeted = manual(root.appendingPathComponent("moved/recall").path)
    try retargeted.write(to: f.codex)
    #expect(await moved.status(.codex) == .unmanaged)
    #expect(try await moved.connect(.codex) == .unmanaged)
    #expect(try await moved.disconnect(.codex) == .unmanaged)
    #expect(try Data(contentsOf: f.codex) == retargeted)
    #expect(try Data(contentsOf: receipt) == oldReceipt)
    #expect(!FileManager.default.fileExists(atPath: owner.path))
}
