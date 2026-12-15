import ArgumentParser
import Foundation
import RecallKeychain
import RecallServer

struct HookCommand: ParsableCommand {
    static let configuration = CommandConfiguration(
        commandName: "hook",
        abstract: "Print context for an AI assistant's hooks, such as Claude Code's SessionStart.",
        subcommands: [SessionStartHookCommand.self, PromptSubmitHookCommand.self]
    )
}

struct SessionStartHookCommand: ParsableCommand {
    static let configuration = CommandConfiguration(
        commandName: "session-start",
        abstract: "Print a short note of recent work for Claude Code to read when a session starts."
    )

    static let header: String =
        "Recall's screen memory, the same as get_current_context then. "
        + "Use this note only for the user's first message; "
        + "call get_current_context for later questions. "
        + "Use Recall's other tools for older days or specifics."

    @OptionGroup var data: DataOptions

    func run() throws {
        guard
            let queries = try ServerSetup.recordedQueries(
                dataDirectory: data.directory,
                keyStore: KeychainKeyStore(allowsInteraction: false)
            )
        else {
            return
        }
        let context = try queries.currentContext(QueryParameters([:]))
        print(Self.brief(context))
    }

    static func brief(_ context: String) -> String {
        header + "\n" + context
    }
}
