import Foundation
import Testing

@testable import RecallCLI

@Test func codexSetupRequiresExplicitSelection() throws {
    let standard = try ConnectCommand.parse([])
    let claude = try ConnectCommand.parse(["--client", "claude"])
    let codex = try ConnectCommand.parse(["--client", "codex"])
    #expect(standard.client == .claude)
    #expect(claude.client == .claude)
    #expect(codex.client == .codex)
    #expect(throws: (any Error).self) { try ConnectCommand.parse(["--client", "other"]) }
}

private let setup = CodexSetup(
    recall: URL(fileURLWithPath: "/Apps/Recall Test/recall"),
    dataDirectory: URL(fileURLWithPath: "/Volumes/It's a test/$data")
)

private let matchingServer = #"""
    [{"name":"recall","enabled":true,"transport":{
        "type":"stdio","command":"/Apps/Recall Test/recall",
        "args":["mcp","--data-dir","/Volumes/It's a test/$data"]
    }}]
    """#

private func withCodex(_ script: String, check: (URL) throws -> Void) throws {
    let folder = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
    try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: false)
    defer { try? FileManager.default.removeItem(at: folder) }
    let executable = folder.appendingPathComponent("codex")
    let source = """
        #!/bin/sh
        cd "${0%/*}" || exit 1
        printf '%s\\n' "$@" >> calls
        \(script)
        """
    try source.write(to: executable, atomically: true, encoding: .utf8)
    try FileManager.default.setAttributes([.posixPermissions: 0o755], ofItemAtPath: executable.path)
    try check(folder)
}

@Test func codexSetupPassesLiteralArgumentsOnlyOnce() throws {
    let script = """
        if [ "$2" = add ]; then
            touch added
        elif [ -f added ]; then
            cat <<'END'
        \(matchingServer)
        END
        else
            echo '[{"name":"other","enabled":true,"transport":{"type":"streamable_http"}}]'
        fi
        """
    try withCodex(script) { folder in
        try setup.connect(path: folder.path)
        try setup.connect(path: folder.path)
        let calls = try String(contentsOf: folder.appendingPathComponent("calls"), encoding: .utf8)
        let list = ["mcp", "list", "--json"]
        let add = [
            "mcp", "add", "recall", "--", setup.recall.path, "mcp", "--data-dir",
            setup.dataDirectory.path,
        ]
        #expect(calls.components(separatedBy: "\n") == list + add + list + [""])
    }
}

@Test(arguments: [
    "exit 1",
    "echo malformed",
    "cat <<'END'\n" + matchingServer.replacingOccurrences(of: "true", with: "false") + "\nEND",
    "cat <<'END'\n" + matchingServer.replacingOccurrences(of: "$data", with: "other") + "\nEND",
    #"echo '[{"name":"recall","enabled":true,"transport":{"type":"streamable_http"}}]'"#,
    #"echo '[{"name":"recall","enabled":true,"transport":{"type":"stdio","command":"/other","args":[]}}]'"#,
])
func codexSetupNeverAddsOnConflictOrUnreadableList(_ script: String) throws {
    try withCodex(script) { folder in
        #expect(throws: (any Error).self) { try setup.connect(path: folder.path) }
        let calls = try String(contentsOf: folder.appendingPathComponent("calls"), encoding: .utf8)
        #expect(calls == "mcp\nlist\n--json\n")
    }
}

@Test func codexSetupReportsMissingCLIAndFailedAdd() throws {
    #expect(throws: (any Error).self) { try setup.connect(path: nil) }
    try withCodex(#"if [ "$2" = list ]; then echo '[]'; else exit 1; fi"#) { folder in
        #expect(throws: (any Error).self) { try setup.connect(path: folder.path) }
    }
}

@Test func codexSetupRecognizesAIAppsRegistration() throws {
    let server = matchingServer.replacingOccurrences(
        of: #"$data"]"#,
        with: #"$data","--registration","\#(UUID().uuidString)"]"#
    )
    try withCodex("cat <<'END'\n" + server + "\nEND") { folder in
        try setup.connect(path: folder.path)
        let calls = try String(contentsOf: folder.appendingPathComponent("calls"), encoding: .utf8)
        #expect(calls == "mcp\nlist\n--json\n")
    }
}
