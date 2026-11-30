import Foundation
import Testing

private func runCommentCheck(in files: [String: String]) async throws -> (Int32, String) {
    let root = FileManager.default.temporaryDirectory
        .appendingPathComponent("recall-comment-check-\(UUID().uuidString)")
    defer { try? FileManager.default.removeItem(at: root) }
    let scripts = root.appendingPathComponent("scripts")
    try FileManager.default.createDirectory(at: scripts, withIntermediateDirectories: true)
    let script = scripts.appendingPathComponent("check-no-comments.sh")
    try FileManager.default.copyItem(
        at: ScriptSandbox.repoRoot.appendingPathComponent("scripts/check-no-comments.sh"),
        to: script
    )
    for (path, text) in files {
        let url = root.appendingPathComponent(path)
        try FileManager.default.createDirectory(
            at: url.deletingLastPathComponent(),
            withIntermediateDirectories: true
        )
        try text.write(to: url, atomically: true, encoding: .utf8)
    }
    return try await offTheTestThreads {
        let initialize = Process()
        initialize.executableURL = URL(fileURLWithPath: "/usr/bin/git")
        initialize.arguments = ["init", "--quiet", root.path]
        initialize.standardOutput = FileHandle.nullDevice
        initialize.standardError = FileHandle.nullDevice
        try initialize.run()
        initialize.waitUntilExit()
        let process = Process()
        process.executableURL = URL(fileURLWithPath: "/bin/bash")
        process.arguments = [script.path]
        let pipe = Pipe()
        process.standardOutput = pipe
        process.standardError = pipe
        try process.run()
        let output = pipe.fileHandleForReading.readDataToEndOfFile()
        process.waitUntilExit()
        return (process.terminationStatus, String(decoding: output, as: UTF8.self))
    }
}

@Test func theCommentCheckReadsGitignoreAndBench() async throws {
    let (status, output) = try await runCommentCheck(in: [
        ".gitignore": "# note\n.build/\n",
        "bench/measure.py": "x = 1  # note\n",
    ])
    #expect(status != 0)
    #expect(output.contains(".gitignore:1"))
    #expect(output.contains("bench/measure.py:1"))
}

@Test func theCommentCheckPassesWithoutBenchOrSources() async throws {
    let (status, output) = try await runCommentCheck(in: [".gitignore": ".build/\n"])
    #expect(status == 0)
    #expect(output.contains("No comments in 2 files."))
}
