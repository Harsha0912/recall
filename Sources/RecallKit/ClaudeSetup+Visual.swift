import Foundation

extension VisualLaunch {
    static let claudeRemoveArguments = ["mcp", "remove", "--scope", "user", serverName]

    public var claudeArguments: [String] {
        ["mcp", "add", "--scope", "user", Self.serverName, "--", command] + arguments
    }

    public var claudeCommand: String {
        let launch = ([command] + arguments).map(ClaudeSetup.quoted).joined(separator: " ")
        return "claude mcp add --scope user \(Self.serverName) -- \(launch)"
    }

    public func connectClaude(
        using claude: URL,
        environment: [String: String] = ProcessInfo.processInfo.environment,
        output: FileHandle? = nil,
        mayReplace: (ClaudeEntry) -> Bool = { _ in false }
    ) -> ClaudeConnection {
        ClaudeEntryChange(
            name: Self.serverName,
            claude: claude,
            environment: environment,
            output: output
        ).connect(
            adding: claudeArguments,
            matches: { $0.runs(command, arguments) && $0.variables.isEmpty },
            mayReplace: mayReplace
        )
    }

    public static func isRecallEntry(
        _ entry: ClaudeEntry,
        recall: URL,
        dataDirectory: URL
    ) -> Bool {
        guard let id = entry.arguments.last.flatMap(UUID.init(uuidString:)) else { return false }
        let registration = VisualRegistration(kind: .claudeCode, id: id, created: .distantPast)
        let launch = VisualLaunch(
            recall: recall,
            dataDirectory: dataDirectory,
            registration: registration
        )
        return entry.isOnlyCommand(launch.command, launch.arguments)
    }

    public static func disconnectClaude(
        using claude: URL?,
        recall: URL,
        dataDirectory: URL,
        environment: [String: String] = ProcessInfo.processInfo.environment
    ) -> ClaudeRemoval {
        do {
            guard let entry = try ClaudeEntry.saved(serverName, environment: environment) else {
                return .notListed
            }
            guard isRecallEntry(entry, recall: recall, dataDirectory: dataDirectory) else {
                return .different(entry)
            }
        } catch {
            return .unreadable
        }
        guard let claude else { return .failed }
        let change = ClaudeEntryChange(
            name: serverName,
            claude: claude,
            environment: environment,
            output: .nullDevice
        )
        _ = change.run(claudeRemoveArguments, output: .nullDevice)
        do {
            return try ClaudeEntry.saved(serverName, environment: environment) == nil
                ? .removed : .failed
        } catch {
            return .failed
        }
    }
}
