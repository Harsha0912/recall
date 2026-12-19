import Foundation

struct ScriptSandbox {
    static let repoRoot = URL(fileURLWithPath: #filePath)
        .deletingLastPathComponent()
        .deletingLastPathComponent()
        .deletingLastPathComponent()

    static let testKeychainService = "io.github.harsha0912.recall.script-tests"

    let root: URL
    var home: URL { root.appendingPathComponent("home") }
    var prefix: URL { root.appendingPathComponent("Applications") }
    var binDir: URL { root.appendingPathComponent("bin") }
    var dataDir: URL { root.appendingPathComponent("data") }
    var fakeApp: URL { root.appendingPathComponent("build/Recall.app") }
    var installedApp: URL { prefix.appendingPathComponent("Recall.app") }
    var link: URL { binDir.appendingPathComponent("recall") }
    var callLog: URL { root.appendingPathComponent("calls.log") }
    private var fakeTools: URL { root.appendingPathComponent("fake-tools") }

    init() throws {
        root = FileManager.default.temporaryDirectory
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

    func remove() {
        try? FileManager.default.removeItem(at: root)
    }

    func run(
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
        let finalEnvironment = environment
        return try await offTheTestThreads {
            let process = Process()
            if inTerminal {
                process.executableURL = URL(fileURLWithPath: "/usr/bin/script")
                process.arguments = ["-q", "/dev/null", "/bin/bash", scriptPath] + arguments
            } else {
                process.executableURL = URL(fileURLWithPath: "/bin/bash")
                process.arguments = [scriptPath] + arguments
            }
            process.environment = finalEnvironment
            process.standardInput = FileHandle.nullDevice
            let pipe = Pipe()
            process.standardOutput = pipe
            process.standardError = pipe
            try process.run()
            let data = pipe.fileHandleForReading.readDataToEndOfFile()
            process.waitUntilExit()
            return (process.terminationStatus, String(decoding: data, as: UTF8.self))
        }
    }

    func install(_ extra: [String] = []) async throws -> (status: Int32, output: String) {
        try await run(
            "install.sh",
            ["--app", fakeApp.path, "--prefix", prefix.path, "--bin-dir", binDir.path] + extra
        )
    }

    func uninstall(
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

    func addFakeTool(_ name: String, _ text: String) throws {
        try writeExecutable(fakeTools.appendingPathComponent(name), text)
    }

    func calls() -> [String] {
        let text = (try? String(contentsOf: callLog, encoding: .utf8)) ?? ""
        return text.split(separator: "\n").map(String.init)
    }

    func exists(_ url: URL) -> Bool {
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

func offTheTestThreads<Value: Sendable>(
    _ work: @escaping @Sendable () throws -> Value
) async throws -> Value {
    try await withCheckedThrowingContinuation { continuation in
        DispatchQueue.global().async {
            continuation.resume(with: Result { try work() })
        }
    }
}
