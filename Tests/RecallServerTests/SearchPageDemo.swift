import Foundation
import RecallCore
import RecallKit
import RecallStorage
import Testing

@testable import RecallServer

/// Runs the server on made-up history, so you can try the search page
/// without your real recordings. Skipped unless you ask for it:
///
///     RECALL_UI_DEMO_PORT=3940 swift test --filter serveASearchPageDemo
///
/// It prints a one-time link to open within two minutes. The history lives
/// in a temporary folder with keys that exist only in memory, so it never
/// touches ~/Recall or the Keychain. It stops after RECALL_UI_DEMO_SECONDS
/// (600 by default) and deletes the folder. For another link, send
/// `POST /v1/ui/ticket` with the token from the `server-token` file it prints.
@Test(.enabled(if: ProcessInfo.processInfo.environment["RECALL_UI_DEMO_PORT"] != nil))
func serveASearchPageDemo() async throws {
    let environment = ProcessInfo.processInfo.environment
    let port = try #require(UInt16(environment["RECALL_UI_DEMO_PORT"] ?? ""))
    let seconds = Double(environment["RECALL_UI_DEMO_SECONDS"] ?? "") ?? 600
    let folder = FileManager.default.temporaryDirectory
        .appendingPathComponent("recall-ui-demo-\(UUID().uuidString)")
    defer { try? FileManager.default.removeItem(at: folder) }
    let database = try RecallDatabase.open(in: folder, keyStore: InMemoryKeyStore())
    let mediaKey = DatabaseKey.random()
    let mediaFiles = LazyMediaFiles {
        try EncryptedFileStore(
            dataDirectory: folder,
            key: mediaKey,
            playbackFolder: folder.appendingPathComponent("playback")
        )
    }
    try await DemoHistory.save(in: database, mediaFiles: mediaFiles, folder: folder, now: Date())

    let server = HTTPServer(
        queries: RecallQueries(
            database: database,
            searcher: ServiceSearch(
                database: database,
                engine: nil,
                unavailableReason: { "This demo has no meaning model." }
            ),
            control: RecordingControl(dataDirectory: folder),
            dataDirectory: folder,
            mediaFiles: mediaFiles
        ),
        dataDirectory: folder
    )
    let bound = try await server.start(port: port)
    defer { server.stop() }
    // Standard error, because `swift test` holds back what a test prints
    // on standard output until the test ends.
    let link = try #require(try server.searchPageURL())
    FileHandle.standardError.write(
        Data(
            """
            Demo server on http://127.0.0.1:\(bound) for \(Int(seconds)) seconds.
            Token file: \(ServerToken(dataDirectory: folder).fileURL.path)
            Open within two minutes: \(link)

            """.utf8
        )
    )
    try await Task.sleep(for: .seconds(seconds))
}

/// The made-up history: a few apps over three days, a short conversation,
/// and one moment whose text is an attempt to inject HTML into the page.
private enum DemoHistory {
    /// Saves the moments, the speech and an 8-frame video around them.
    static func save(
        in database: RecallDatabase,
        mediaFiles: LazyMediaFiles,
        folder: URL,
        now: Date
    ) async throws {
        for moment in moments(now: now) {
            try database.moments.insert(moment)
        }
        for record in speech(now: now) {
            try database.transcripts.insert(record)
        }
        await SyntheticVideo.record(
            database: database,
            mediaFiles: mediaFiles,
            dataDirectory: folder,
            start: now.addingTimeInterval(-730),
            count: 8,
            spacing: 10,
            width: 960,
            height: 600
        )
    }

    static func moments(now: Date) -> [Moment] {
        let minute: TimeInterval = 60
        let day: TimeInterval = 86_400
        return [
            screen(
                now - 12 * minute,
                "Safari",
                "Quarterly budget",
                "https://example.com/budget",
                "Quarterly budget review: design spend is up 12 percent, travel is flat."
            ),
            screen(
                now - 11.5 * minute,
                "Numbers",
                "Budget 2027.numbers",
                nil,
                "Budget totals by team. Design 48,000. Research 31,500."
            ),
            screen(
                now - 11 * minute,
                "Notes",
                #""><img src=x onerror=alert(1)>"#,
                "javascript:alert(1)",
                #"budget trap <script>alert('xss')</script> and "><img src=x onerror=alert(1)>"#
            ),
            screen(
                now - day - 30 * minute,
                "Mail",
                "Re: budget for the offsite",
                nil,
                "Can we keep the offsite budget under 5,000? The venue quote came in high."
            ),
            screen(
                now - 3 * day,
                "Safari",
                "Flight confirmation",
                "https://example.com/trip",
                "Your flight SFO to JFK leaves Tuesday at 7:05 AM."
            ),
        ]
    }

    static func speech(now: Date) -> [TranscriptRecord] {
        let lines = [
            ("Me", "Let us go over the budget before Friday."),
            ("Speaker 2", "The design budget looks fine to me."),
            ("Me", "Send me the numbers after the call."),
            ("Speaker 2", "Will do, I will share the sheet."),
        ]
        return lines.enumerated().map { index, line in
            let start = now.addingTimeInterval(-700 + Double(index) * 15)
            return TranscriptRecord(
                stream: .mic,
                startedAt: start,
                endedAt: start.addingTimeInterval(10),
                speaker: line.0,
                text: line.1
            )
        }
    }

    private static func screen(
        _ time: Date,
        _ app: String,
        _ title: String,
        _ url: String?,
        _ text: String
    ) -> Moment {
        Moment(
            timestamp: time,
            appName: app,
            bundleID: "com.example.\(app.lowercased())",
            windowTitle: title,
            url: url,
            text: text,
            source: .accessibility
        )
    }
}
