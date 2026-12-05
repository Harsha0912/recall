import ArgumentParser

struct DigestCommand: AsyncParsableCommand {
    static let configuration = CommandConfiguration(
        commandName: "digest",
        abstract: "Write, show and export the daily digest made by a local model.",
        subcommands: [DigestWorkerCommand.self]
    )
}
