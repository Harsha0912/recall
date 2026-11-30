import Foundation

/// A throwaway folder for running install.sh and uninstall.sh against a
/// fake Recall.app.
///
/// HOME, the data folder, the install folder and the link folder all point
/// inside it, and a fake `security` command comes first on PATH. So a test
/// can never touch ~/Applications, ~/Recall or a real Keychain item, even if
/// a script has a bug.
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
    /// Every call to the fake `recall` and the fake `security`, one per line.
    var callLog: URL { root.appendingPathComponent("calls.log") }
    private var fakeTools: URL { root.appendingPathComponent("fake-tools") }

    init() throws {
        root = FileManager.default.temporaryDirectory
            .appendingPathComponent("recall-script-tests-\(UUID().uuidString)")
        try makeFakeApp()
        try writeExecutable(
            fakeTools.appendingPathComponent("security"),
            "#!/bin/sh\necho \"security $*\" >> \"$FAKE_CALL_LOG\"\n"
        )
        try FileManager.default.createDirectory(at: home, withIntermediateDirectories: true)
    }

    func remove() {
        try? FileManager.default.removeItem(at: root)
    }

    /// Runs a script from scripts/ with the system's /bin/bash, the old
    /// bash 3.2 every Mac has, so the scripts work without Homebrew.
    func run(
        _ script: String,
        _ arguments: [String],
        keychainService: String? = testKeychainService
    ) async throws -> (status: Int32, output: String) {
        var environment = [
            "HOME": home.path,
            "PATH": "\(fakeTools.path):/usr/bin:/bin:/usr/sbin:/sbin",
            "RECALL_DATA_DIR": dataDir.path,
            "FAKE_CALL_LOG": callLog.path,
        ]
        environment["RECALL_KEYCHAIN_SERVICE"] = keychainService
        let scriptPath = Self.repoRoot.appendingPathComponent("scripts/\(script)").path
        let finalEnvironment = environment
        return try await offTheTestThreads {
            let process = Process()
            process.executableURL = URL(fileURLWithPath: "/bin/bash")
            process.arguments = [scriptPath] + arguments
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

    /// The common install: the fake app into the sandbox.
    func install(_ extra: [String] = []) async throws -> (status: Int32, output: String) {
        try await run(
            "install.sh",
            ["--app", fakeApp.path, "--prefix", prefix.path, "--bin-dir", binDir.path] + extra
        )
    }

    func uninstall(
        _ extra: [String] = [],
        keychainService: String? = testKeychainService
    ) async throws -> (status: Int32, output: String) {
        try await run(
            "uninstall.sh",
            ["--prefix", prefix.path, "--bin-dir", binDir.path] + extra,
            keychainService: keychainService
        )
    }

    func calls() -> [String] {
        let text = (try? String(contentsOf: callLog, encoding: .utf8)) ?? ""
        return text.split(separator: "\n").map(String.init)
    }

    func exists(_ url: URL) -> Bool {
        FileManager.default.fileExists(atPath: url.path)
    }

    /// A folder shaped like Recall.app whose two programs are tiny shell
    /// scripts. It is not signed, which install.sh warns about.
    private func makeFakeApp() throws {
        let macOS = fakeApp.appendingPathComponent("Contents/MacOS")
        try FileManager.default.createDirectory(at: macOS, withIntermediateDirectories: true)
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
