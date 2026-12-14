import Darwin
import Foundation

struct CodexProfile: Sendable {
    let executable: URL
    let home: URL
    var timeout: DispatchTimeInterval = .seconds(5)

    static func executable(in roots: [URL]) -> URL? {
        for root in roots {
            let target = root.appendingPathComponent("bin/codex").resolvingSymlinksInPath()
            guard target.path.hasPrefix(root.path + "/"),
                FileManager.default.isExecutableFile(atPath: target.path),
                let info = try? FileManager.default.attributesOfItem(atPath: target.path),
                info[.type] as? FileAttributeType == .typeRegular,
                let uid = info[.ownerAccountID] as? NSNumber,
                uid.uint32Value == 0 || uid.uint32Value == geteuid(),
                let mode = info[.posixPermissions] as? NSNumber,
                mode.intValue & 0o022 == 0
            else { continue }
            return target
        }
        return nil
    }

    private struct Server: Decodable {
        let name: String
        let enabled: Bool
        let transport: Transport

        struct Transport: Decodable {
            let type: String
            let command: String?
            let args: [String]?
            let usesDefaults: Bool

            private struct Field: CodingKey {
                let stringValue: String
                var intValue: Int? { nil }
                init(stringValue: String) { self.stringValue = stringValue }
                init?(intValue: Int) { return nil }
            }

            init(from decoder: Decoder) throws {
                let fields = try decoder.container(keyedBy: Field.self)
                type = try fields.decode(String.self, forKey: Field(stringValue: "type"))
                command = try fields.decodeIfPresent(
                    String.self,
                    forKey: Field(stringValue: "command")
                )
                args = try fields.decodeIfPresent([String].self, forKey: Field(stringValue: "args"))
                usesDefaults = fields.allKeys.allSatisfy { key in
                    switch key.stringValue {
                    case "type", "command", "args": return true
                    case "env", "env_vars", "cwd":
                        if (try? fields.decodeNil(forKey: key)) == true { return true }
                        if key.stringValue == "env" {
                            let env = try? fields.nestedContainer(keyedBy: Field.self, forKey: key)
                            return env?.allKeys.isEmpty == true
                        }
                        return key.stringValue == "env_vars"
                            && (try? fields.nestedUnkeyedContainer(forKey: key).isAtEnd) == true
                    default: return false
                    }
                }
            }
        }
    }

    func read(
        _ data: Data?,
        server: AIRegistration,
        implicitDirectory: @autoclosure () -> URL?
    ) throws -> AIProfile {
        if let data, String(data: data, encoding: .utf8) == nil { throw AISetupError.unsafe }
        if data == nil && !FileManager.default.fileExists(atPath: home.path) {
            return AIProfile(state: .available) { try generatedBlock($0) }
        }
        let list = try run(["mcp", "list", "--json"], in: home)
        let entries = try JSONDecoder().decode([Server].self, from: list)
            .filter { $0.name == "recall" }
        guard let existing = entries.first else {
            return AIProfile(state: .available) { server in
                let block = try generatedBlock(server)
                return (data ?? Data()) + block
            }
        }
        guard entries.count == 1, existing.enabled, existing.transport.type == "stdio",
            let command = existing.transport.command
        else { return AIProfile(state: .conflict) }
        if existing.transport.args == ["mcp"] {
            guard data != nil, command.hasPrefix("/"),
                command.utf8.elementsEqual(server.command.utf8),
                existing.transport.usesDefaults,
                let directory = implicitDirectory()?.standardizedFileURL.path,
                directory.utf8.elementsEqual(server.directory.utf8)
            else { return AIProfile(state: .conflict) }
            return AIProfile(state: .unmanaged)
        }
        let current = command == server.command
        if current && existing.transport.args == server.baseArgs {
            return AIProfile(state: .unmanaged)
        }
        guard existing.transport.args == server.args, var data else {
            return AIProfile(state: .conflict)
        }
        let block = try generatedBlock(
            AIRegistration(command: command, directory: server.directory, id: server.id)
        )
        guard let range = data.range(of: block),
            data.range(of: block, in: range.upperBound..<data.endIndex) == nil,
            let tail = String(data: data[range.upperBound...], encoding: .utf8)
        else { return AIProfile(state: .conflict) }
        let rest = tail.trimmingCharacters(in: .whitespacesAndNewlines)
        guard rest.isEmpty || (rest.hasPrefix("[") && !rest.hasPrefix("[mcp_servers.recall."))
        else {
            return AIProfile(state: .conflict)
        }
        data.replaceSubrange(range, with: tail.isEmpty ? Data() : Data([10]))
        if current { return AIProfile(state: .registered) { _ in data } }
        return AIProfile(state: .available) { [data] server in
            try data + generatedBlock(server)
        }
    }

    private func generatedBlock(_ server: AIRegistration) throws -> Data {
        let temp = FileManager.default.temporaryDirectory.resolvingSymlinksInPath()
            .appendingPathComponent(UUID().uuidString)
        try FileManager.default.createDirectory(
            at: temp,
            withIntermediateDirectories: false,
            attributes: [.posixPermissions: 0o700]
        )
        defer { try? FileManager.default.removeItem(at: temp) }
        _ = try run(
            ["mcp", "add", "recall", "--", server.command] + server.args,
            in: temp,
            isolated: true
        )
        let file = ProfileFile(url: temp.appendingPathComponent("config.toml"))
        guard let block = try file.read(), String(data: block, encoding: .utf8) != nil,
            block.starts(with: "[mcp_servers.recall]".utf8)
        else { throw AISetupError.unsafe }
        return Data([10]) + block
    }

    private func run(_ arguments: [String], in folder: URL, isolated: Bool = false) throws -> Data {
        let environment = [
            "HOME": isolated ? folder.path : FileManager.default.homeDirectoryForCurrentUser.path,
            "CODEX_HOME": folder.path,
            "PATH": "/usr/bin:/bin:/opt/homebrew/bin:/usr/local/bin",
        ]
        let output = FileManager.default.temporaryDirectory
            .appendingPathComponent(UUID().uuidString)
        let fd = open(output.path, O_CREAT | O_EXCL | O_RDWR | O_CLOEXEC, 0o600)
        guard fd >= 0 else { throw AISetupError.unsafe }
        let handle = FileHandle(fileDescriptor: fd, closeOnDealloc: true)
        defer { try? handle.close() }
        guard unlink(output.path) == 0 else { throw AISetupError.unsafe }
        let process = Process()
        process.executableURL = executable
        process.arguments = arguments
        process.currentDirectoryURL = folder
        process.environment = environment
        process.standardInput = FileHandle.nullDevice
        process.standardOutput = handle
        process.standardError = FileHandle.nullDevice
        let done = DispatchSemaphore(value: 0)
        process.terminationHandler = { _ in done.signal() }
        try Task.checkCancellation()
        try process.run()
        let deadline = DispatchTime.now() + timeout
        while done.wait(timeout: min(deadline, .now() + .milliseconds(100))) == .timedOut {
            if Task.isCancelled || DispatchTime.now() >= deadline {
                if process.isRunning { process.terminate() }
                try Task.checkCancellation()
                throw AISetupError.unsafe
            }
        }
        guard process.terminationStatus == 0, try handle.seekToEnd() <= 4_194_304 else {
            throw AISetupError.unsafe
        }
        try handle.seek(toOffset: 0)
        return try handle.readToEnd() ?? Data()
    }
}
