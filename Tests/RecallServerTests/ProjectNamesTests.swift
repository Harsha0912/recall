import Foundation
import Testing

@testable import RecallServer

private func folder(_ parts: String...) throws -> URL {
    let url = parts.reduce(FileManager.default.temporaryDirectory) {
        $0.appendingPathComponent($1)
    }
    try FileManager.default.createDirectory(at: url, withIntermediateDirectories: true)
    return url
}

private func write(_ text: String, to url: URL) throws {
    try Data(text.utf8).write(to: url)
}

@Test func aFolderOutsideAnyRepositoryIsMatchedByItsName() {
    #expect(ProjectNames.names(for: "/Users/sam/Code/Example") == ["Example"])
    #expect(ProjectNames.names(for: "/Users/sam/groceries/") == ["groceries"])
    #expect(ProjectNames.names(for: "/").isEmpty)
}

@Test func aRepositoryIsMatchedByItsFolderAndItsRemoteName() throws {
    let base = "recall-project-\(UUID().uuidString)"
    defer {
        try? FileManager.default.removeItem(
            at: FileManager.default.temporaryDirectory.appendingPathComponent(base)
        )
    }
    let root = try folder(base, "app-clone")
    let git = try folder(base, "app-clone", ".git")
    try write(
        "[core]\n\tbare = false\n[remote \"upstream\"]\n\turl = https://x/other.git\n"
            + "[remote \"origin\"]\n\turl = git@github.com:Harsha0912/recall.git\n",
        to: git.appendingPathComponent("config")
    )
    let sources = try folder(base, "app-clone", "Sources", "RecallKit")

    #expect(ProjectNames.names(for: root.path) == ["app-clone", "recall"])
    #expect(ProjectNames.names(for: sources.path) == ["app-clone", "recall"])
}

@Test func aWorktreeIsMatchedByTheMainRepositorysRemote() throws {
    let base = "recall-worktree-\(UUID().uuidString)"
    defer {
        try? FileManager.default.removeItem(
            at: FileManager.default.temporaryDirectory.appendingPathComponent(base)
        )
    }
    let main = try folder(base, "recall", ".git")
    try write(
        "[remote \"origin\"]\n\turl = https://github.com/Harsha0912/recall\n",
        to: main.appendingPathComponent("config")
    )
    let entry = try folder(base, "recall", ".git", "worktrees", "fix-123")
    try write("../..\n", to: entry.appendingPathComponent("commondir"))
    let tree = try folder(base, "wt-fix-123")
    try write("gitdir: \(entry.path)\n", to: tree.appendingPathComponent(".git"))

    #expect(ProjectNames.names(for: tree.path) == ["wt-fix-123", "recall"])
}

@Test(arguments: [
    ("git@github.com:Harsha0912/recall.git", "recall"),
    ("https://github.com/Harsha0912/recall", "recall"),
    (" ssh://git@host:22/team/app.git ", "app"),
])
func remoteURLsNameTheirRepository(url: String, name: String) {
    #expect(ProjectNames.repositoryName(inRemote: url) == name)
}
