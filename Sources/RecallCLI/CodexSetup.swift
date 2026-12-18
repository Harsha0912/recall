import ArgumentParser
import Foundation
import RecallKit

struct CodexSetup {
    let recall: URL
    let dataDirectory: URL

    enum VisualCleanup: Equatable {
        case removed, notListed, leftAlone
    }

    static let visualConflict =
        "Codex already has a \(VisualLaunch.serverName) server that is different, disabled or "
        + "not set up for this Recall and data folder, so nothing was changed. Review it with "
        + "`codex mcp get \(VisualLaunch.serverName)`. Remove it with "
        + "`codex mcp remove \(VisualLaunch.serverName)` only if you want to replace it, "
        + "then run this again."

    func connect(path: String?) throws {
        let codex = try executable(in: path)
        let servers = try list(codex)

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

    func connectVisual(path: String?, now: Date) throws {
        let codex = try executable(in: path)
        let existing = try list(codex).filter { $0.name == VisualLaunch.serverName }
        let store = VisualRegistrations(dataDirectory: dataDirectory)
        guard existing.isEmpty else {
            guard existing.count == 1, let saved = try? store.registration(for: .codex),
                existing[0].matchesVisual(launch(saved))
            else { throw ValidationError(Self.visualConflict) }
            return
        }
        let entry = launch(try store.register(.codex, now: now))
        _ = try run(
            codex,
            ["mcp", "add", VisualLaunch.serverName, "--", entry.command] + entry.arguments
        )
    }

    func disconnectVisual(_ revoked: VisualRegistration?, path: String?) -> VisualCleanup {
        guard let codex = try? executable(in: path),
            let existing = try? list(codex).filter({ $0.name == VisualLaunch.serverName })
        else { return .leftAlone }
        guard !existing.isEmpty else { return .notListed }
        guard existing.count == 1, let revoked, existing[0].matchesVisual(launch(revoked)),
            (try? run(codex, ["mcp", "remove", VisualLaunch.serverName])) != nil,
            let remaining = try? list(codex),
            !remaining.contains(where: { $0.name == VisualLaunch.serverName })
        else { return .leftAlone }
        return .removed
    }

    private func launch(_ registration: VisualRegistration) -> VisualLaunch {
        VisualLaunch(recall: recall, dataDirectory: dataDirectory, registration: registration)
    }

    private func executable(in path: String?) throws -> URL {
        guard
            let codex = (path ?? "").split(separator: ":")
                .map({ URL(fileURLWithPath: String($0)).appendingPathComponent("codex") })
                .first(where: { FileManager.default.isExecutableFile(atPath: $0.path) })
        else {
            throw ValidationError("Install the Codex CLI and put `codex` on your PATH, then retry.")
        }
        return codex
    }

    private func list(_ codex: URL) throws -> [CodexMCPServer] {
        let output = try run(codex, ["mcp", "list", "--json"])
        guard let servers = try? JSONDecoder().decode([CodexMCPServer].self, from: output) else {
            throw ValidationError(
                "Cannot read `codex mcp list --json`. Update the Codex CLI and retry."
            )
        }
        return servers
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

private extension CodexMCPServer {
    func matchesVisual(_ launch: VisualLaunch) -> Bool {
        guard enabled, transport.type == "stdio", transport.usesDefaults,
            let command = transport.command, let args = transport.args
        else { return false }
        return command.utf8.elementsEqual(launch.command.utf8)
            && args.elementsEqual(launch.arguments) { $0.utf8.elementsEqual($1.utf8) }
    }
}
