import Foundation
import RecallCore
import RecallKit
import RecallTestSupport
import Testing

@testable import RecallServer
@testable import RecallStorage

private let atlas = "/Users/sam/Code/atlas"
private let hidden = ShareFilter(bundleIDs: ["com.example.Vault"], hosts: [])
private let lastTime = "Last time in this project"

private func projectQueries(now: Date) throws -> RecallQueries {
    let folder = temporaryFolder()
    let database = try RecallDatabase.open(in: folder, keyStore: InMemoryKeyStore())
    let start = now.addingTimeInterval(-50 * 3_600)
    let windows: [(String, String, String?, Int)] = [
        ("Xcode", "Main.swift — atlas", nil, 20),
        ("Safari", "Pull Request #3 · sam/atlas", "https://github.com/sam/atlas/pull/3", 5),
        ("Terminal", "atlas — zsh", nil, 2),
        ("Slack", "general", nil, 10),
        ("Vault", "atlas keys", nil, 30),
    ]
    var minute = 0
    for (app, title, url, count) in windows {
        for _ in 0..<count {
            try database.moments.insert(
                Moment(
                    timestamp: start.addingTimeInterval(Double(minute * 60)),
                    appName: app,
                    bundleID: "com.example.\(app)",
                    windowTitle: title,
                    url: url,
                    text: "",
                    source: .accessibility
                )
            )
            minute += 1
        }
    }
    return RecallQueries(
        database: database,
        searcher: ServiceSearch(database: database, engine: nil),
        control: RecordingControl(dataDirectory: folder),
        dataDirectory: folder
    )
}

private func lines(_ note: String) -> [String] {
    note.components(separatedBy: "\n")
}

@Test func currentContextWithCwdSaysWhenTheProjectWasLastWorkedOn() throws {
    let now = Date()
    let queries = try projectQueries(now: now).hiding(hidden)

    let note = try queries.currentContext(QueryParameters(["cwd": atlas], now: now))

    let newest = now.addingTimeInterval(-50 * 3_600 + 26 * 60)
    let day = RecallQueries.dayFormatter(.current).string(from: newest)
    #expect(lines(note).contains { $0.hasPrefix("\(lastTime) (atlas): \(day)") })
    let windows = try #require(lines(note).first { $0.hasPrefix("Top windows here") })
    #expect(
        windows
            == "Top windows here over 7 days: Xcode: Main.swift — atlas (20 min); "
            + "Safari: Pull Request #3 · sam/atlas (5 min); Terminal: atlas — zsh (2 min)"
    )
    #expect(note.utf8.count <= RecallQueries.currentByteLimit)
}

@Test func currentContextWithoutCwdHasNoProjectSection() throws {
    let now = Date()
    let queries = try projectQueries(now: now)

    let note = try queries.currentContext(QueryParameters([:], now: now))

    #expect(!note.contains(lastTime))
    #expect(!note.contains("Top windows here"))
}

@Test func currentContextWithAnUnknownProjectAddsNothing() throws {
    let now = Date()
    let queries = try projectQueries(now: now)

    let note = try queries.currentContext(
        QueryParameters(["cwd": "/Users/sam/Code/zebra"], now: now)
    )

    #expect(!note.contains(lastTime))
    #expect(!note.contains("Top windows here"))
}

@Test func theProjectSectionLeavesOutHiddenApps() async throws {
    let now = Date()
    let all = try projectQueries(now: now)
    let server = MCPServer(queries: all.hiding(hidden))
    let message =
        #"{"jsonrpc":"2.0","id":1,"method":"tools/call","params":"#
        + #"{"name":"get_current_context","arguments":{"cwd":"/Users/sam/Code/atlas"}}}"#

    let data = try #require(await server.handle(Data(message.utf8)))
    let reply = String(decoding: data, as: UTF8.self)
    let unfiltered = try all.currentContext(QueryParameters(["cwd": atlas], now: now))

    #expect(reply.contains(lastTime))
    #expect(!reply.contains("Vault"))
    #expect(!reply.contains("atlas keys"))
    #expect(unfiltered.contains("Vault: atlas keys (29 min)"))
}

@Test func theProjectSectionStaysUnderTheLimitAndOutranksRecentLines() {
    let visits = (0..<100).map { index in
        WindowVisit(
            app: "Safari",
            windowTitle: "\(String(repeating: "日", count: 30)) \(index)",
            url: nil,
            firstSeen: Date(timeIntervalSince1970: 1_764_288_000),
            lastSeen: Date(timeIntervalSince1970: 1_764_288_000 + Double(index * 60))
        )
    }
    let label = String(repeating: "😀", count: 15)
    let project = RecallQueries.ProjectNote(
        last: "\(lastTime) (\(label)): Mon Dec 14, 09:00 to 10:30",
        windows: (0..<3).map { "Xcode: \(label) \($0) (12 min)" }
    )

    let onScreen = Dictionary(
        uniqueKeysWithValues: visits.map { visit in
            (DayRecap.WindowKey(app: visit.app, title: visit.windowTitle, url: nil), 60.0)
        }
    )

    let note = RecallQueries.currentContext(
        minutes: 30,
        visits: visits,
        onScreen: onScreen,
        searches: [],
        pinned: ["09:30 Notes: Groceries"],
        project: project,
        now: Date(timeIntervalSince1970: 1_764_295_200),
        timeZone: TimeZone(identifier: "UTC") ?? .current
    )

    #expect(note.utf8.count <= RecallQueries.currentByteLimit)
    #expect(lines(note).contains(project.last))
    let windows = project.windows.joined(separator: "; ")
    #expect(note.contains("Top windows here over 7 days: " + windows))
    #expect(note.contains("more entries left out"))
}

@Test func projectContextRequiresACompleteNameInTheTitleOrURL() {
    let project = WeekReview.Project(name: "app", words: ["app", "team-app"])
    func matches(_ title: String, _ url: String? = nil) -> Bool {
        let moment = Moment(
            timestamp: Date(),
            appName: "Browser",
            bundleID: "com.example.Browser",
            windowTitle: title,
            url: url,
            text: "",
            source: .accessibility
        )
        return RecallQueries.projectNote(
            moments: [moment],
            away: [],
            project: project,
            timeZone: .current
        ) != nil
    }

    #expect(!matches("WhatsApp"))
    #expect(!matches("Store", "https://apple.com"))
    #expect(!matches("my-app-tools"))
    #expect(!matches("app_server"))
    #expect(!matches("Project", "https://example.com/team/app2"))
    #expect(!matches("app.xcodeproj.backup"))
    #expect(!matches("app.gitlab"))
    #expect(!matches("app界"))
    #expect(matches("app.xcodeproj — Xcode"))
    #expect(matches("team-app.xcworkspace"))
    #expect(matches("Remote", "https://example.com/team/app.git"))
    #expect(matches("WhatsApp — APP"))
    #expect(matches("File.swift — team-app"))
    #expect(matches("Pull request", "https://example.com/team/App/pull/1"))
}
