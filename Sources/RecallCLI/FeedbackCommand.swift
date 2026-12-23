import ArgumentParser
import Foundation
import RecallCore
import RecallKeychain
import RecallKit
import RecallStorage

struct FeedbackCommand: ParsableCommand {
    static let configuration = CommandConfiguration(
        commandName: "feedback",
        abstract: "Review a short stretch of the record on this Mac.",
        subcommands: [FeedbackPreviewCommand.self]
    )
}

struct FeedbackPreviewCommand: ParsableCommand {
    static let configuration = CommandConfiguration(
        commandName: "preview",
        abstract: "Print a local HTML review of at most 15 seconds to standard output.",
        discussion: """
            Shows timed speech, its clip and the gaps in each audio track. Screen samples \
            appear only with --frames, and only when the front app at each capture is proven \
            and passes the exclusion, hidden-app, deletion and display checks. Frames are \
            decoded in memory. The page goes only to standard output and nothing is sent.
            """
    )

    @OptionGroup var data: DataOptions

    @Option(help: "Start of the range, UTC ISO 8601, such as 2026-12-15T20:14:03.250Z.")
    var from: String

    @Option(help: "The marked instant inside the range, UTC ISO 8601.")
    var at: String

    @Option(help: "End of the range, excluded, UTC ISO 8601. At most 15 seconds after --from.")
    var until: String

    @Flag(help: "Include before, at and after screen samples in this one preview.")
    var frames = false

    @Option(help: "Only this display (a display ID). Needed when several were recorded.")
    var display: UInt32?

    func validate() throws {
        do {
            _ = try selection()
        } catch let error as FeedbackRequestError {
            throw ValidationError(error.description)
        }
    }

    func selection() throws -> FeedbackSelection {
        try FeedbackSelection(from: from, at: at, until: until)
    }

    func run() throws {
        let directory = data.directory
        guard
            let database = try RecallDatabase.openExisting(in: directory)?.hiding(ShareFilter())
        else {
            let line = MissingDatabase.line(in: directory) + " No preview made.\n"
            FileHandle.standardError.write(Data(line.utf8))
            throw ExitCode.failure
        }
        let store = RecordedFeedbackStore(database: database) {
            guard let key = try KeychainKeyStore().readKey(named: .media) else {
                throw FeedbackRequestError("The media key is missing.")
            }
            return try EncryptedFileStore(dataDirectory: directory, key: key)
        }
        let policy = FeedbackPolicy(config: try ConfigFile.load(dataDirectory: directory))
        let selection = try selection()
        print(
            try RunLoopWait.run { [frames, display] in
                try await Self.render(
                    selection: selection,
                    frames: frames,
                    display: display,
                    store: store,
                    policy: policy
                )
            }
        )
    }

    func render(store: any FeedbackStore, policy: FeedbackPolicy) async throws -> String {
        try await Self.render(
            selection: try selection(),
            frames: frames,
            display: display,
            store: store,
            policy: policy
        )
    }

    static func render(
        selection: FeedbackSelection,
        frames: Bool,
        display: UInt32?,
        store: any FeedbackStore,
        policy: FeedbackPolicy
    ) async throws -> String {
        FeedbackPage.html(
            try await FeedbackReview.make(
                selection: selection,
                frames: frames,
                display: display,
                store: store,
                policy: policy
            )
        )
    }
}
