import Foundation
import RecallProcessTestSupport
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
    _ = try await runProcess(
        URL(fileURLWithPath: "/usr/bin/git"),
        ["init", "--quiet", root.path]
    )
    let result = try await runProcess(URL(fileURLWithPath: "/bin/bash"), [script.path])
    return (result.status, result.output)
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
