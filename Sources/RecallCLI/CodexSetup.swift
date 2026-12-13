import ArgumentParser
import Foundation

struct CodexSetup {
    let recall: URL
    let dataDirectory: URL

    private struct Server: Decodable {
        let name: String
        let enabled: Bool
        let transport: Transport

        struct Transport: Decodable {
            let type: String
            let command: String?
            let args: [String]?
        }
    }

    func connect(path: String?) throws {
        guard
            let codex = (path ?? "").split(separator: ":")
                .map({ URL(fileURLWithPath: String($0)).appendingPathComponent("codex") })
                .first(where: { FileManager.default.isExecutableFile(atPath: $0.path) })
        else {
            throw ValidationError("Install the Codex CLI and put `codex` on your PATH, then retry.")
        }

        let list = try run(codex, ["mcp", "list", "--json"])
        guard let servers = try? JSONDecoder().decode([Server].self, from: list) else {
            throw ValidationError(
                "Cannot read `codex mcp list --json`. Update the Codex CLI and retry."
            )
        }

        let args = ["mcp", "--data-dir", dataDirectory.standardizedFileURL.path]
        let existing = servers.filter { $0.name == "recall" }
        if let server = existing.first {
            guard existing.count == 1, server.enabled, server.transport.type == "stdio",
                server.transport.command == recall.path, let configured = server.transport.args,
                configured == args
                    || (configured.count == args.count + 2
                        && configured.starts(with: args + ["--registration"])
                        && UUID(uuidString: configured.last ?? "") != nil)
            else {
                throw ValidationError(
                    "Codex already has a different or disabled recall server. Review it with "
                        + "`codex mcp get recall`. Remove it with `codex mcp remove recall` only if you want to replace it."
                )
            }
            return
        }

        _ = try run(codex, ["mcp", "add", "recall", "--", recall.path] + args)
    }

    private func run(_ executable: URL, _ arguments: [String]) throws -> Data {
        let process = Process()
        let output = Pipe()
        process.executableURL = executable
        process.arguments = arguments
        process.standardInput = FileHandle.nullDevice
        process.standardOutput = output
        process.standardError = FileHandle.nullDevice
        do {
            try process.run()
        } catch {
            throw ValidationError("Cannot launch `codex`. Check your Codex CLI installation.")
        }
        let data = output.fileHandleForReading.readDataToEndOfFile()
        process.waitUntilExit()
        guard process.terminationStatus == 0 else {
            throw ValidationError(
                "`codex mcp \(arguments[1])` failed. Check `codex mcp list` and your Codex configuration."
            )
        }
        return data
    }
}
