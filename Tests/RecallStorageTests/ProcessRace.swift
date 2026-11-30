import Foundation

/// Starts several copies of `RecallTestHelper` that all wait for one "go"
/// file, then creates it, so they open the same data folder at once.
///
/// Real processes, not threads: the hazards these tests guard against
/// (two programs making a key, two programs migrating a file) only exist
/// across processes, where no in-memory lock can help.
struct ProcessRace {
    let dataDirectory: URL
    /// The folder that holds the shared file-backed keys.
    let keysFolder: URL
    var environment: [String: String] = [:]

    /// The helper sits next to the test bundle in the build folder.
    static var helperURL: URL? {
        if let override = ProcessInfo.processInfo.environment["RECALL_TEST_HELPER"] {
            return URL(fileURLWithPath: override)
        }
        // Find the test binary that holds this code, then its build folder.
        var info = Dl_info()
        guard dladdr(#dsohandle, &info) != 0, let path = info.dli_fname else { return nil }
        var folder = URL(fileURLWithPath: String(cString: path))
        while folder.pathComponents.count > 1, folder.pathExtension != "xctest" {
            folder.deleteLastPathComponent()
        }
        let candidate = folder.deletingLastPathComponent()
            .appendingPathComponent("RecallTestHelper")
        return FileManager.default.isExecutableFile(atPath: candidate.path) ? candidate : nil
    }

    /// Runs `copies` helpers with `command` and returns each one's output line.
    /// Blocks its thread, so call it from a GCD thread or a synchronous test.
    func run(_ command: String, copies: Int) throws -> [String] {
        guard let helper = Self.helperURL else {
            throw CocoaError(.fileNoSuchFile, userInfo: [NSFilePathErrorKey: "RecallTestHelper"])
        }
        let goFile = dataDirectory.deletingLastPathComponent()
            .appendingPathComponent("go-\(UUID().uuidString)")
        var processes: [(Process, Pipe)] = []
        for _ in 0..<copies {
            let process = Process()
            let pipe = Pipe()
            process.executableURL = helper
            process.arguments = [command, dataDirectory.path, keysFolder.path, goFile.path]
            process.environment = ProcessInfo.processInfo.environment.merging(environment) { $1 }
            process.standardOutput = pipe
            process.standardError = pipe
            try process.run()
            processes.append((process, pipe))
        }
        // Give every copy time to start and reach the wait before "go".
        Thread.sleep(forTimeInterval: 0.5)
        FileManager.default.createFile(atPath: goFile.path, contents: nil)
        defer { try? FileManager.default.removeItem(at: goFile) }
        return processes.map { process, pipe in
            let output = pipe.fileHandleForReading.readDataToEndOfFile()
            process.waitUntilExit()
            return String(decoding: output, as: UTF8.self)
                .trimmingCharacters(in: .whitespacesAndNewlines)
        }
    }
}

/// Runs blocking `work` on a GCD thread, so waiting for child processes
/// never holds one of the few threads Swift concurrency shares.
func onGCDThread<Value: Sendable>(
    _ work: @escaping @Sendable () throws -> Value
) async throws -> Value {
    try await withCheckedThrowingContinuation { continuation in
        DispatchQueue.global().async {
            continuation.resume(with: Swift.Result { try work() })
        }
    }
}

/// A new empty folder under the temp folder for one test.
func makeTemporaryFolder(_ name: String) throws -> URL {
    let folder = FileManager.default.temporaryDirectory
        .appendingPathComponent("recall-\(name)-\(UUID().uuidString)")
    try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
    return folder
}
