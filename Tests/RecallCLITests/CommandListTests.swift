import Testing

@testable import RecallCLI

@Test func everyMilestoneTwoCommandIsRegistered() {
    let names = RecallCommand.configuration.subcommands.compactMap {
        $0.configuration.commandName
    }
    for name in [
        "pause", "resume", "call-mode", "delete", "status", "permissions", "server", "mcp",
    ] {
        #expect(names.contains(name), "missing recall \(name)")
    }
}
