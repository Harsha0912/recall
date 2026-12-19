import CryptoKit
import Foundation
import RecallCore
import RecallKit
import RecallServer
import RecallStorage
import Testing

@testable import RecallApp

@Test(.enabled(if: ProcessInfo.processInfo.environment["RECALL_PANEL_SCALE_TEST"] == "1"))
func panelScaleThreeDays() async throws {
    let folder = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
    try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: false)
    defer {
        do {
            try FileManager.default.removeItem(at: folder)
        } catch {
            Issue.record("Could not remove synthetic benchmark database")
        }
    }
    let database = try RecallDatabase.open(in: folder, keyStore: InMemoryKeyStore())
    let panel = PanelSearch(
        context: CaptureContext(
            config: RecallConfig(dataDirectory: folder),
            hardware: .heavy,
            database: database,
            mediaFiles: LazyMediaFiles { throw CocoaError(.featureUnsupported) }
        ),
        search: ServiceSearch(database: database, engine: nil)
    )
    let start = Date(timeIntervalSince1970: 1_700_000_000)
    let apps = ["Browser", "Editor", "Mail", "Calendar", "Notes"]
    let speakers = ["Speaker 1", "Speaker 2", "Speaker 3"]
    let topics = [
        "Review the revised delivery forecast and highlight overdue shipments.",
        "Compare mobile checkout completion against last quarter's results.",
        "Confirm the launch dates with design and schedule an accessibility review.",
        "Investigate missing invoice totals in the monthly reconciliation report.",
        "Check inventory levels before approving the warehouse transfer.",
        "Update the training guide with the new return policy and examples.",
        "Summarize customer interviews and flag requests for the next release.",
    ]
    let screens = 10_800
    let rareIndex = 137
    func timestamp(_ index: Int) -> Date {
        start.addingTimeInterval(Double(index * 24))
    }
    try database.inTransaction {
        for index in 0..<screens {
            let app = apps[index % apps.count]
            let project = index == rareIndex ? "Kingfisher" : "Region \(index % 31)"
            let lines = (0..<(4 + index % 16)).map { row in
                let topic = topics[(index + row) % topics.count]
                return "Ticket \(index + row) • Team \((index + row) % 21) • \(topic)"
            }
            try database.moments.insert(
                Moment(
                    timestamp: timestamp(index),
                    appName: app,
                    bundleID: "test.\(app)",
                    windowTitle: "Weekly review \(project)",
                    text: "Project \(project)\n" + lines.joined(separator: "\n"),
                    source: .accessibility
                )
            )
            if index % 10 == 9 {
                let time = timestamp(index).addingTimeInterval(6)
                try database.transcripts.insert(
                    TranscriptRecord(
                        stream: .system,
                        startedAt: time,
                        endedAt: time.addingTimeInterval(8),
                        speaker: speakers[index % speakers.count],
                        text:
                            "For project \(index), let's do the following. \(topics[index % topics.count])"
                    )
                )
            }
        }
    }
    print("screens=\(screens) speech=\(screens / 10)")
    try await measurePanel("recent") {
        try await panel.results(.init(query: "")).items
    } validate: { items in
        let latest = timestamp(screens - 1)
        try #require(items.count >= 2)
        #expect(items[0].time == latest.addingTimeInterval(6))
        #expect(items[1].time == latest)
        guard case .audio = items[0].source, case .screen = items[1].source else {
            Issue.record("Expected speech followed by a screen")
            return
        }
    }
    try await measurePanel("filters") {
        try await panel.filters()
    } validate: { choices in
        #expect(choices.apps.sorted() == apps.sorted())
        #expect(choices.speakers.sorted() == speakers.sorted())
    }
    try await measurePanel("common") {
        try await panel.results(.init(query: "project", mode: .keyword)).items
    } validate: { items in
        #expect(items.count == 20)
        #expect(items.allSatisfy { $0.snippet.localizedCaseInsensitiveContains("project") })
    }
    try await measurePanel("rare") {
        try await panel.results(.init(query: "kingfisher", mode: .keyword)).items
    } validate: { items in
        #expect(items.count == 1)
        #expect(items.first?.time == timestamp(rareIndex))
        #expect(items.first?.snippet.localizedCaseInsensitiveContains("kingfisher") == true)
    }
    try await measurePages("recent", panel, .init(query: "", limit: 40))
    try await measurePages("common", panel, .init(query: "project", mode: .keyword, limit: 40))
}

private func measurePages(
    _ name: String,
    _ panel: PanelSearch,
    _ request: RecallKit.SearchRequest
) async throws {
    var page = try await panel.page(request)
    var keys = Set(page.items.map(\.rowKey))
    func signature(_ item: SearchItem) -> String {
        let stamp = Int(item.time.timeIntervalSince1970)
        return "\(stamp)|\(item.snippet)|\(item.similar)"
    }
    var signatures = page.items.map(signature)
    var samples: [Double] = []
    for _ in 0..<25 {
        let next = try #require(page.next)
        let start = ContinuousClock.now
        page = try await panel.page(after: next)
        let elapsed = start.duration(to: .now).components
        samples.append(Double(elapsed.seconds) * 1000 + Double(elapsed.attoseconds) / 1e15)
        #expect(page.items.count == request.limit)
        for item in page.items { #expect(keys.insert(item.rowKey).inserted) }
        signatures += page.items.map(signature)
    }
    #expect(keys.count == 1040)
    let sequence = try JSONEncoder().encode(signatures)
    let checksum = Data(SHA256.hash(data: sequence)).base64EncodedString()
    print("\(name) ordered rows digest=\(checksum)")
    let shown = samples.map { String(format: "%.1f", $0) }.joined(separator: ",")
    print("\(name) pages rows=\(keys.count) page_ms=\(shown)")
}

private func measurePanel<Value>(
    _ name: String,
    operation: () async throws -> Value,
    validate: (Value) throws -> Void
) async throws {
    try validate(await operation())
    var samples: [Double] = []
    for _ in 0..<21 {
        let start = ContinuousClock.now
        let value = try await operation()
        let elapsed = start.duration(to: .now).components
        try validate(value)
        samples.append(Double(elapsed.seconds) * 1000 + Double(elapsed.attoseconds) / 1e15)
    }
    samples.sort()
    print("\(name) n=\(samples.count) median_ms=\(samples[10]) p95_ms=\(samples[19])")
}
