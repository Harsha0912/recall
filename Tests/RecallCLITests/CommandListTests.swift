import Testing

@testable import RecallCLI

@Test func everyMilestoneTwoCommandIsRegistered() {
    let names = RecallCommand.configuration.subcommands.compactMap {
        $0.configuration.commandName
    }
    for name in [
        "pause", "resume", "call-mode", "delete", "retention", "status", "permissions",
        "server", "mcp", "login-item", "ui", "quit",
    ] {
        #expect(names.contains(name), "missing recall \(name)")
    }
}
