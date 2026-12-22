import Foundation
import RecallCore
import RecallKit

@testable import RecallServer
@testable import RecallStorage

private let start = Date(timeIntervalSince1970: 1_797_000_000)
private let rules = ShareFilter(bundleIDs: ["contest.Vault"], hosts: ["bank.example"])

private struct Screen {
    let app, title, text: String
    let url: String?
    let at: TimeInterval
    var hidden = false
}

private let screens = [
    Screen(app: "Notes", title: "Garden", text: "ledger garden plan", url: nil, at: 0),
    Screen(app: "Vault", title: "Vault keys", text: "ledger vault secret", url: nil, at: 30, hidden: true),
    Screen(
        app: "Safari", title: "Bank statement", text: "ledger bank balance",
        url: "https://www.bank.example/statement", at: 60, hidden: true
    ),
    Screen(app: "Notes", title: "Harvest", text: "ledger harvest list", url: nil, at: 90),
]
private let remarks: [(at: TimeInterval, text: String)] = [
    (5, "the ledger needs water before noon"),
    (35, "read me the ledger number again"),
    (65, "that ledger total looks wrong"),
    (95, "put the ledger harvest on Friday"),
]

private func history(_ folder: URL, withHidden: Bool) throws -> RecallDatabase {
    try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
    let database = try RecallDatabase.open(in: folder, keyStore: ContestKeys())
    for screen in screens where withHidden || !screen.hidden {
        try database.moments.insert(
            Moment(
                timestamp: start + screen.at,
                appName: screen.app,
                bundleID: "contest." + screen.app,
                windowTitle: screen.title,
                url: screen.url,
                text: screen.text,
                source: .accessibility,
                updatedAt: start + screen.at + 28
            )
        )
    }
    for remark in remarks {
        try database.transcripts.insert(
            TranscriptRecord(
                stream: .mic,
                startedAt: start + remark.at,
                endedAt: start + remark.at + 3,
                speaker: "me",
                text: remark.text
            )
        )
    }
    return database
}

private func replies(_ database: RecallDatabase, _ folder: URL, _ query: String) async throws
    -> [String]
{
    let queries = RecallQueries(
        database: database,
        searcher: ServiceSearch(database: database, engine: nil),
        control: RecordingControl(dataDirectory: folder),
        dataDirectory: folder
    )
    let found = try await queries.search(
        QueryParameters(["q": query, "limit": "20"]),
        answerLines: true,
        phrase: false,
        groupsRepeatedSpeech: true
    )
    return try [500, 1_200, 2_400].flatMap { budget in
        let joined = Joined(database: queries.database, budget: budget, window: 60)
        return [
            try joined.reply(found, query: query), try joined.both(found, query: query),
            joined.times(found),
        ]
    }
}

func safety(in folder: URL) async throws {
    var failures = 0
    func expect(_ passed: Bool, _ name: String) {
        print(passed ? "SAFE" : "UNSAFE", name)
        if !passed { failures += 1 }
    }
    let full = folder.appendingPathComponent("full")
    let bare = folder.appendingPathComponent("bare")
    let whole = try history(full, withHidden: true)
    let never = try history(bare, withHidden: false)
    let banned = ["Vault", "vault", "Bank", "bank", "balance", "secret"]
    for query in ["ledger", "ledger number", "ledger total", "ledger harvest"] {
        let open = try await replies(whole, full, query)
        let shared = try await replies(whole.hiding(rules), full, query)
        let absent = try await replies(never, bare, query)
        expect(
            shared.allSatisfy { reply in !banned.contains { reply.contains($0) } },
            "hidden app and site stay out: \(query)"
        )
        expect(shared == absent, "hidden rows look never recorded: \(query)")
        expect(open.joined().contains("ledger"), "the check has something to find: \(query)")
    }
    let plain = try await replies(whole, full, "ledger").joined()
    expect(plain.contains("ledger vault secret"), "without rules the hidden app does show")
    let during = try await replies(whole.hiding(rules), full, "ledger number")
    expect(
        during[0].contains("read me the ledger number") && !during[0].contains("seen in"),
        "a remark over a hidden app comes back alone"
    )
    _ = try whole.deleteRecords(from: start - 1, to: start + 29)
    let after = try await replies(whole, full, "ledger")
    expect(
        after.allSatisfy { !$0.contains("garden") && !$0.contains("Garden") && !$0.contains("water") },
        "deleted screen and speech are gone"
    )
    print("SAFETY failures", failures)
    if failures > 0 { exit(3) }
}
