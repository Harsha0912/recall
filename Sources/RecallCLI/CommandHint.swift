import ArgumentParser

enum CommandHint {
    static func afterFailing(_ arguments: [String]) -> String? {
        guard let hint = message(for: arguments) else { return nil }
        do {
            _ = try RecallCommand.parseAsRoot(arguments)
            return nil
        } catch {
            return RecallCommand.exitCode(for: error).isSuccess ? nil : hint
        }
    }

    static func message(
        for arguments: [String],
        root: any ParsableCommand.Type = RecallCommand.self
    ) -> String? {
        var command = root
        var path = [name(of: root)]
        for word in arguments {
            let choices = command.configuration.subcommands
            guard !choices.isEmpty, command.configuration.defaultSubcommand == nil,
                !word.hasPrefix("-"), word != "help"
            else { return nil }
            if let next = choices.first(where: { names(of: $0).contains(word) }) {
                command = next
                path.append(name(of: next))
                continue
            }
            let here = path.joined(separator: " ")
            let suggestions = close(to: word, in: choices, at: here) + elsewhere(word, in: root)
            let unknown = "There is no \(here) \(shown(word)) command."
            guard !suggestions.isEmpty else {
                return "\(unknown) To see the commands, run: \(here) --help"
            }
            let lines = suggestions.map { "  \($0.path)  \($0.abstract)" }
            return ([unknown + " Did you mean:"] + lines).joined(separator: "\n")
        }
        return nil
    }

    private struct Suggestion {
        var path: String
        var abstract: String
    }

    private static func name(of command: any ParsableCommand.Type) -> String {
        command.configuration.commandName ?? ""
    }

    private static func names(of command: any ParsableCommand.Type) -> [String] {
        [name(of: command)] + command.configuration.aliases
    }

    private static func shown(_ word: String) -> String {
        String(word.prefix(40)).map {
            $0.isLetter || $0.isNumber || "-_.".contains($0) ? "\($0)" : "?"
        }
        .joined()
    }

    private static func close(
        to word: String,
        in choices: [any ParsableCommand.Type],
        at path: String
    ) -> [Suggestion] {
        guard word.count <= 40 else { return [] }
        let typed = word.lowercased()
        let allowed = typed.count < 5 ? 1 : 2
        let near = choices.filter { $0.configuration.shouldDisplay }.map {
            (command: $0, distance: distance(typed, name(of: $0)))
        }
        guard let best = near.map({ $0.distance }).min(), best <= allowed else { return [] }
        return near.filter { $0.distance == best }.map {
            Suggestion(
                path: "\(path) \(name(of: $0.command))",
                abstract: $0.command.configuration.abstract
            )
        }
    }

    private static func elsewhere(_ word: String, in root: any ParsableCommand.Type)
        -> [Suggestion]
    {
        func search(_ command: any ParsableCommand.Type, _ path: String) -> [Suggestion] {
            command.configuration.subcommands.filter { $0.configuration.shouldDisplay }.flatMap {
                child -> [Suggestion] in
                let here = "\(path) \(name(of: child))"
                let found =
                    names(of: child).contains(word)
                    ? [Suggestion(path: here, abstract: child.configuration.abstract)] : []
                return found + search(child, here)
            }
        }
        let found = search(root, name(of: root))
        return found.count <= 3 ? found : []
    }

    static func distance(_ left: String, _ right: String) -> Int {
        let a = Array(left)
        let b = Array(right)
        guard !a.isEmpty, !b.isEmpty else { return max(a.count, b.count) }
        var rows = [Array(0...b.count)]
        for i in 1...a.count {
            var row = [i] + Array(repeating: 0, count: b.count)
            for j in 1...b.count {
                let change = a[i - 1] == b[j - 1] ? 0 : 1
                row[j] = min(rows[i - 1][j] + 1, row[j - 1] + 1, rows[i - 1][j - 1] + change)
                if i > 1, j > 1, a[i - 1] == b[j - 2], a[i - 2] == b[j - 1] {
                    row[j] = min(row[j], rows[i - 2][j - 2] + 1)
                }
            }
            rows.append(row)
        }
        return rows[a.count][b.count]
    }
}
