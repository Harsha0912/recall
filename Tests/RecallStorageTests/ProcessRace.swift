import Foundation
import RecallProcessTestSupport

struct ProcessRace {
    let dataDirectory: URL
    let keysFolder: URL
    var environment: [String: String] = [:]

    static var helperURL: URL? {
        if let override = ProcessInfo.processInfo.environment["RECALL_TEST_HELPER"] {
            return URL(fileURLWithPath: override)
        }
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

    func run(_ command: String, copies: Int) async throws -> [String] {
        guard let helper = Self.helperURL else {
            throw CocoaError(.fileNoSuchFile, userInfo: [NSFilePathErrorKey: "RecallTestHelper"])
        }
        let goFile = dataDirectory.deletingLastPathComponent()
            .appendingPathComponent("go-\(UUID().uuidString)")
        var processes: [TestProcess] = []
        defer { processes.forEach { $0.stop() } }
        for _ in 0..<copies {
            processes.append(
                try TestProcess(
                    helper,
                    [command, dataDirectory.path, keysFolder.path, goFile.path],
                    environment: ProcessInfo.processInfo.environment.merging(environment) { $1 }
                )
            )
        }
        try await Task.sleep(for: .milliseconds(500))
        FileManager.default.createFile(atPath: goFile.path, contents: nil)
        defer { try? FileManager.default.removeItem(at: goFile) }
        var outputs: [String] = []
        for process in processes {
            let output = try await process.finish().output
            outputs.append(output.trimmingCharacters(in: .whitespacesAndNewlines))
        }
        return outputs
    }
}

func onGCDThread<Value: Sendable>(
    _ work: @escaping @Sendable () throws -> Value
) async throws -> Value {
    try await withCheckedThrowingContinuation { continuation in
        DispatchQueue.global().async {
            continuation.resume(with: Swift.Result { try work() })
        }
    }
}

func makeTemporaryFolder(_ name: String) throws -> URL {
    let folder = FileManager.default.temporaryDirectory
        .appendingPathComponent("recall-\(name)-\(UUID().uuidString)")
    try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
    return folder
}
