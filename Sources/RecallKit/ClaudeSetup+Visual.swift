import Foundation

extension VisualLaunch {
    public static let claudeRemoveArguments = ["mcp", "remove", "--scope", "user", serverName]

    public var claudeArguments: [String] {
        ["mcp", "add", "--scope", "user", Self.serverName, "--", command] + arguments
    }

    public var claudeCommand: String {
        let launch = ([command] + arguments).map(ClaudeSetup.quoted).joined(separator: " ")
        return "claude mcp remove --scope user \(Self.serverName) 2>/dev/null; "
            + "claude mcp add --scope user \(Self.serverName) -- \(launch)"
    }

    public func connectClaude(using claude: URL, output: FileHandle? = nil) throws -> Int32 {
        try ClaudeSetup.replace(
            using: claude,
            remove: Self.claudeRemoveArguments,
            add: claudeArguments,
            output: output
        )
    }

    public static func disconnectClaude(using claude: URL, output: FileHandle? = nil) throws
        -> Int32
    {
        let remove = Process()
        remove.executableURL = claude
        remove.arguments = claudeRemoveArguments
        remove.environment = ClaudeSetup.environment(for: claude)
        remove.standardOutput = output ?? FileHandle.nullDevice
        remove.standardError = output ?? FileHandle.nullDevice
        try remove.run()
        remove.waitUntilExit()
        return remove.terminationStatus
    }
}
