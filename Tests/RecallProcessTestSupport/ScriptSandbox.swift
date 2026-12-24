import Foundation
import RecallTestFolders

public struct ScriptSandbox: Sendable {
    public static let repoRoot = URL(fileURLWithPath: #filePath)
        .deletingLastPathComponent()
        .deletingLastPathComponent()
        .deletingLastPathComponent()

    public static let testKeychainService = "io.github.harsha0912.recall.script-tests"

    public let root: URL
    public var home: URL { root.appendingPathComponent("home") }
    public var prefix: URL { root.appendingPathComponent("Applications") }
    public var binDir: URL { root.appendingPathComponent("bin") }
    public var dataDir: URL { root.appendingPathComponent("data") }
    public var fakeApp: URL { root.appendingPathComponent("build/Recall.app") }
    public var installedApp: URL { prefix.appendingPathComponent("Recall.app") }
    public var link: URL { binDir.appendingPathComponent("recall") }
    public var callLog: URL { root.appendingPathComponent("calls.log") }
    private var fakeTools: URL { root.appendingPathComponent("fake-tools") }

    public init() throws {
        root = TestRunFolder.url
            .appendingPathComponent("recall-script-tests-\(UUID().uuidString)")
        try makeFakeApp()
        try addFakeTool("bash-env", "kill() { return 1; }\n")
        try addFakeTool("pgrep", "#!/bin/sh\nexit 1\n")
        try addFakeTool("lsof", "#!/bin/sh\nexit 1\n")
        for name in ["open", "osascript"] {
            try addFakeTool(name, "#!/bin/sh\necho \(name) >> \"$FAKE_CALL_LOG\"\nexit 1\n")
        }
        try addFakeTool(
            "codesign",
            """
            #!/bin/sh
            if [ "$1" = "--verify" ]; then
                [ "$2" = "--deep" ] && [ "$3" = "--strict" ] && [ -f "$4/signature" ] && [ ! -f "$4/invalid" ]
            elif [ -f "$2/signature" ]; then
                cat "$2/signature" >&2
            else
                echo "$2: code object is not signed at all" >&2
                exit 1
            fi
            """
        )
        try writeExecutable(
            fakeTools.appendingPathComponent("security"),
            "#!/bin/sh\necho \"security $*\" >> \"$FAKE_CALL_LOG\"\n"
        )
        try FileManager.default.createDirectory(at: home, withIntermediateDirectories: true)
    }

    public func remove() {
        try? FileManager.default.removeItem(at: root)
    }

    public func run(
        _ script: String,
        _ arguments: [String],
        keychainService: String? = testKeychainService,
        dataDirectory: String? = nil,
        inTerminal: Bool = false
    ) async throws -> (status: Int32, output: String) {
        var environment = [
            "HOME": home.path,
            "BASH_ENV": fakeTools.appendingPathComponent("bash-env").path,
            "PATH": "\(fakeTools.path):/usr/bin:/bin:/usr/sbin:/sbin",
            "RECALL_DATA_DIR": dataDirectory ?? dataDir.path,
            "FAKE_CALL_LOG": callLog.path,
        ]
        environment["RECALL_KEYCHAIN_SERVICE"] = keychainService
        let scriptPath = Self.repoRoot.appendingPathComponent("scripts/\(script)").path
        let command = ["/bin/bash", scriptPath] + arguments
        let words = inTerminal ? ["/usr/bin/script", "-q", "/dev/null"] + command : command
        let result = try await runProcess(
            URL(fileURLWithPath: words[0]),
            Array(words.dropFirst()),
            environment: environment
        )
        return (result.status, result.output)
    }

    public func install(_ extra: [String] = []) async throws -> (status: Int32, output: String) {
        try await run(
            "install.sh",
            ["--app", fakeApp.path, "--prefix", prefix.path, "--bin-dir", binDir.path] + extra
        )
    }

    public func uninstall(
        _ extra: [String] = [],
        keychainService: String? = testKeychainService,
        dataDirectory: String? = nil,
        inTerminal: Bool = false
    ) async throws -> (status: Int32, output: String) {
        try await run(
            "uninstall.sh",
            ["--prefix", prefix.path, "--bin-dir", binDir.path] + extra,
            keychainService: keychainService,
            dataDirectory: dataDirectory,
            inTerminal: inTerminal
        )
    }

    public func addFakeTool(_ name: String, _ text: String) throws {
        try writeExecutable(fakeTools.appendingPathComponent(name), text)
    }

    public func calls() -> [String] {
        let text = (try? String(contentsOf: callLog, encoding: .utf8)) ?? ""
        return text.split(separator: "\n").map(String.init)
    }

    public func exists(_ url: URL) -> Bool {
        FileManager.default.fileExists(atPath: url.path)
    }

    private func makeFakeApp() throws {
        let macOS = fakeApp.appendingPathComponent("Contents/MacOS")
        try FileManager.default.createDirectory(at: macOS, withIntermediateDirectories: true)
        try PropertyListSerialization.data(
            fromPropertyList: [String: String](),
            format: .xml,
            options: 0
        )
        .write(to: fakeApp.appendingPathComponent("Contents/Info.plist"))
        try writeExecutable(macOS.appendingPathComponent("RecallApp"), "#!/bin/sh\nexit 0\n")
        try writeExecutable(
            macOS.appendingPathComponent("recall"),
            "#!/bin/sh\necho \"recall $*\" >> \"$FAKE_CALL_LOG\"\necho \"fake recall $*\"\n"
        )
    }

    private func writeExecutable(_ url: URL, _ text: String) throws {
        try FileManager.default.createDirectory(
            at: url.deletingLastPathComponent(),
            withIntermediateDirectories: true
        )
        try text.write(to: url, atomically: true, encoding: .utf8)
        try FileManager.default.setAttributes([.posixPermissions: 0o755], ofItemAtPath: url.path)
    }
}
