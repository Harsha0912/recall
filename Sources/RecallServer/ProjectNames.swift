import Foundation

enum ProjectNames {
    static func names(for path: String) -> [String] {
        let folder = URL(fileURLWithPath: path).standardizedFileURL
        guard let root = repositoryRoot(above: folder) else {
            return usable(folder.lastPathComponent).map { [$0] } ?? []
        }
        let candidates = [root.lastPathComponent, remoteName(gitFolder: gitFolder(in: root))]
        var names: [String] = []
        for case let name? in candidates.map({ $0.flatMap(usable) })
        where !names.contains(where: { $0.lowercased() == name.lowercased() }) {
            names.append(name)
        }
        return names
    }

    static func repositoryRoot(above folder: URL) -> URL? {
        let home = FileManager.default.homeDirectoryForCurrentUser.standardizedFileURL.path
        var current = folder
        for _ in 0..<40 {
            guard current.path != home else { return nil }
            let dotGit = current.appendingPathComponent(".git").path
            if FileManager.default.fileExists(atPath: dotGit) {
                return current
            }
            let parent = current.deletingLastPathComponent().standardizedFileURL
            guard parent.path != current.path else { return nil }
            current = parent
        }
        return nil
    }

    static func gitFolder(in root: URL) -> URL {
        let dotGit = root.appendingPathComponent(".git")
        guard let pointer = try? String(contentsOf: dotGit, encoding: .utf8),
            let line = pointer.split(whereSeparator: \.isNewline).first,
            line.hasPrefix("gitdir:")
        else {
            return dotGit
        }
        let target = line.dropFirst("gitdir:".count).trimmingCharacters(in: .whitespaces)
        let worktree = URL(fileURLWithPath: target, relativeTo: dotGit).standardizedFileURL
        guard
            let common = try? String(
                contentsOf: worktree.appendingPathComponent("commondir"),
                encoding: .utf8
            )
        else {
            return worktree
        }
        let relative = common.trimmingCharacters(in: .whitespacesAndNewlines)
        return URL(fileURLWithPath: relative, relativeTo: worktree.appendingPathComponent("x"))
            .standardizedFileURL
    }

    static func remoteName(gitFolder: URL) -> String? {
        guard
            let config = try? String(
                contentsOf: gitFolder.appendingPathComponent("config"),
                encoding: .utf8
            )
        else {
            return nil
        }
        var inOrigin = false
        for raw in config.split(whereSeparator: \.isNewline) {
            let line = raw.trimmingCharacters(in: .whitespaces)
            if line.hasPrefix("[") {
                inOrigin = line == #"[remote "origin"]"#
            } else if inOrigin, line.hasPrefix("url"), let equals = line.firstIndex(of: "=") {
                return repositoryName(inRemote: line[line.index(after: equals)...])
            }
        }
        return nil
    }

    static func repositoryName(inRemote url: some StringProtocol) -> String? {
        let last = url.trimmingCharacters(in: .whitespaces)
            .split(whereSeparator: { $0 == "/" || $0 == ":" }).last
        guard let last else { return nil }
        return last.hasSuffix(".git") ? String(last.dropLast(4)) : String(last)
    }

    private static func usable(_ name: String) -> String? {
        ["", "/", ".", ".."].contains(name) ? nil : name
    }
}
