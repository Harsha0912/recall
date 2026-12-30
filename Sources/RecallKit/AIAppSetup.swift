import Foundation

public enum AIApp: String, CaseIterable, Sendable {
    case claudeDesktop, codex
}

public enum AIAppState: Equatable, Sendable {
    case notInstalled, detected, available, registered, connected, unmanaged, conflict, unavailable
}

package enum AISetupError: LocalizedError {
    case unsafe, changed, slow, undone

    package var errorDescription: String? {
        switch self {
        case .unsafe:
            return
                "Recall could not safely read or update this app’s configuration. Check its settings and try again."
        case .changed:
            return "The configuration changed. Check the app’s settings before trying again."
        case .slow:
            return "Codex took too long to answer. Try again."
        case .undone:
            return "Codex took too long to answer. Recall put its settings back. Try again."
        }
    }
}

public actor AIAppSetup {
    private nonisolated let queue = DispatchSerialQueue(label: "recall.ai-app-setup")
    let recall: URL
    let dataDirectory: URL
    private let implicitDirectory: @Sendable () -> URL?
    let codexConfig: URL
    let claudeConfig: URL
    let installed: @Sendable (AIApp) -> URL?
    let now: @Sendable () -> Date
    private let patience: CodexPatience

    public nonisolated var unownedExecutor: UnownedSerialExecutor {
        queue.asUnownedSerialExecutor()
    }

    public init(recall: URL, dataDirectory: URL) {
        let home = FileManager.default.homeDirectoryForCurrentUser
        let environment = ProcessInfo.processInfo.environment
        let codexHome =
            environment["CODEX_HOME"].map { URL(fileURLWithPath: $0) }
            ?? home.appendingPathComponent(".codex")
        let roots = [
            home.appendingPathComponent(".local"),
            URL(fileURLWithPath: "/opt/homebrew"),
            URL(fileURLWithPath: "/usr/local"),
        ]
        self.init(
            recall: recall,
            dataDirectory: dataDirectory,
            claudeConfig: home.appendingPathComponent(
                "Library/Application Support/Claude/claude_desktop_config.json"
            ),
            codexConfig: codexHome.appendingPathComponent("config.toml"),
            implicitDirectory: {
                guard ProcessInfo.processInfo.environment[DataDirectory.environmentKey] == nil
                else { return nil }
                return DataDirectory.resolve(environment: [:])
            },
            installed: { client in
                switch client {
                case .claudeDesktop:
                    return [
                        URL(fileURLWithPath: "/Applications"),
                        home.appendingPathComponent("Applications"),
                    ]
                    .map { $0.appendingPathComponent("Claude.app/Contents/MacOS/Claude") }
                    .first { FileManager.default.isExecutableFile(atPath: $0.path) }
                case .codex:
                    return CodexProfile.executable(in: roots)
                }
            }
        )
    }

    init(
        recall: URL,
        dataDirectory: URL,
        claudeConfig: URL,
        codexConfig: URL,
        implicitDirectory: @escaping @Sendable () -> URL? = { nil },
        installed: @escaping @Sendable (AIApp) -> URL?,
        now: @escaping @Sendable () -> Date = { Date() },
        patience: CodexPatience = CodexPatience()
    ) {
        self.recall = recall
        self.dataDirectory = dataDirectory
        self.claudeConfig = claudeConfig
        self.codexConfig = codexConfig
        self.implicitDirectory = implicitDirectory
        self.installed = installed
        self.now = now
        self.patience = patience
    }

    public func detect(_ app: AIApp) -> AIAppState {
        installed(app) == nil ? .notInstalled : .detected
    }

    func status(_ app: AIApp) -> AIAppState {
        (try? check(app)) ?? .unavailable
    }

    public func check(_ app: AIApp) throws -> AIAppState {
        do {
            return try perform(app, .inspect)
        } catch AISetupError.slow {
            throw AISetupError.slow
        } catch let error as CancellationError {
            throw error
        } catch {
            return .unavailable
        }
    }

    public func connect(_ app: AIApp) throws -> AIAppState {
        try perform(app, .connect)
    }

    public func disconnect(_ app: AIApp) throws -> AIAppState {
        try perform(app, .disconnect)
    }

    private enum Action { case inspect, connect, disconnect }

    private func perform(_ app: AIApp, _ action: Action) throws -> AIAppState {
        guard let executable = installed(app) else { return .notInstalled }
        let deadline = patience.clock() + patience.whole
        do {
            try Task.checkCancellation()
            let config = ProfileFile(url: app == .codex ? codexConfig : claudeConfig)
            let owner = ProfileFile(
                url: dataDirectory.appendingPathComponent("mcp-\(app.rawValue).json")
            )
            let original = try config.read()
            let saved = try owner.read()
            let registration = try saved.map { try JSONDecoder().decode(UUID.self, from: $0) }
            var server = AIRegistration(
                command: recall.path,
                directory: dataDirectory.standardizedFileURL.path,
                id: registration ?? UUID()
            )
            func profile(_ bytes: Data?) throws -> AIProfile {
                switch app {
                case .claudeDesktop:
                    return try DesktopProfile.read(bytes, server: server)
                case .codex:
                    return try CodexProfile(
                        executable: executable,
                        home: codexConfig.deletingLastPathComponent(),
                        patience: patience,
                        deadline: deadline
                    ).read(
                        bytes,
                        server: server,
                        implicitDirectory: registration == nil ? self.implicitDirectory() : nil
                    )
                }
            }
            let current = try profile(original)
            let state = current.state
            let adding = action == .connect && state == .available
            let removing = action == .disconnect && state == .registered
            guard adding || removing else {
                if state == .registered
                    && server.hasReceipt(for: app, in: dataDirectory, now: now())
                {
                    return .connected
                }
                return state
            }
            if adding && registration != nil {
                server.id = UUID()
            }
            let updated = try current.edit(server)
            let expected: AIAppState = adding ? .registered : .available
            try Task.checkCancellation()
            let ownership = try JSONEncoder().encode(server.id)
            if adding { try owner.replace(saved, with: ownership) }
            do {
                try config.replace(original, with: updated)
            } catch {
                if adding { try owner.replace(ownership, with: saved) }
                throw error
            }
            do {
                guard try profile(updated).state == expected, try config.read() == updated,
                    try owner.read() == (adding ? ownership : saved)
                else { throw AISetupError.changed }
            } catch {
                do {
                    do {
                        try config.replace(updated, with: original)
                    } catch AISetupError.changed {
                        guard try config.read() == original else { throw AISetupError.changed }
                    }
                    if adding, try config.read() == original {
                        try owner.replace(ownership, with: saved)
                    }
                    guard try config.read() == original, try owner.read() == saved else {
                        throw AISetupError.changed
                    }
                } catch {
                    throw AISetupError.changed
                }
                switch error {
                case AISetupError.slow: throw AISetupError.undone
                case is CancellationError: throw error
                default: throw AISetupError.changed
                }
            }
            if removing { try owner.replace(saved, with: nil) }
            return expected
        } catch is CancellationError {
            throw CancellationError()
        } catch let error as AISetupError {
            throw error
        } catch {
            throw AISetupError.unsafe
        }
    }
}

struct AIProfile {
    let state: AIAppState
    var edit: (AIRegistration) throws -> Data = { _ in throw AISetupError.unsafe }
}

struct AIRegistration {
    let command: String
    let directory: String
    var id: UUID

    var baseArgs: [String] { ["mcp", "--data-dir", directory] }
    var args: [String] { baseArgs + ["--registration", id.uuidString] }

    func hasReceipt(for app: AIApp, in folder: URL, now: Date) -> Bool {
        let file = ProfileFile(url: AIApp.receipt(app, folder))
        guard let data = try? file.read(),
            let receipt = try? JSONDecoder().decode(AIReceipt.self, from: data),
            receipt.id == id
        else { return false }
        return (0...300).contains(now.timeIntervalSince(receipt.date))
    }
}

private struct AIReceipt: Codable {
    let id: UUID
    let date: Date
}

extension AIApp {
    fileprivate static func receipt(_ app: AIApp, _ folder: URL) -> URL {
        folder.appendingPathComponent("mcp-\(app.rawValue)-initialized.json")
    }

    public static func recordInitialization(
        registration: UUID,
        client: String,
        in folder: URL,
        at date: Date
    ) throws {
        let app: AIApp
        switch client.lowercased() {
        case "claude-ai", "claude-desktop", "claude desktop": app = .claudeDesktop
        case "codex", "codex-cli", "codex_cli_rs", "codex-mcp-client", "codex-mcp-client-rs":
            app = .codex
        default: return
        }
        let owner = ProfileFile(url: folder.appendingPathComponent("mcp-\(app.rawValue).json"))
        guard let bytes = try owner.read(),
            try JSONDecoder().decode(UUID.self, from: bytes) == registration
        else { return }
        let file = ProfileFile(url: receipt(app, folder))
        let data = try JSONEncoder().encode(AIReceipt(id: registration, date: date))
        try file.replace(file.read(), with: data)
    }
}
