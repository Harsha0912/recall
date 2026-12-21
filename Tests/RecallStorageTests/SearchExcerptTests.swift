import Foundation
import RecallCore
import Testing

@testable import RecallStorage

private let base = 1_800_000_000.0
private let common = ["harbor", "ledger", "quartz", "lantern", "meadow", "orbit"]
private let accented = ["café", "naïve", "résumé", "Ångström"]
private let apps = [
    ("Notes", "com.apple.Notes"), ("Mail", "com.apple.mail"), ("Vault", "com.example.Vault"),
]
private let hidden = ShareFilter(bundleIDs: ["com.example.Vault"], hosts: ["bank.example"])

private func at(_ minute: Int) -> Date {
    Date(timeIntervalSince1970: base + Double(minute * 60))
}

private func seeded(_ seed: UInt64) throws -> RecallDatabase {
    var rng = SeededGenerator(seed: seed &* 0x9E37_79B9_7F4A_7C15)
    let database = try TempDatabase().openDatabase()
    for index in 0..<48 {
        var words = (0..<Int.random(in: 3...12, using: &rng)).map { _ in
            common[Int.random(in: 0..<common.count, using: &rng)]
        }
        if index.isMultiple(of: 5) {
            words.insert(accented[index % accented.count], at: words.count / 2)
        }
        if index == 17 { words.append("zephyrine") }
        let text = index.isMultiple(of: 9) ? "harbor ledger quartz" : words.joined(separator: " ")
        let minute = Int.random(in: 0..<12, using: &rng)
        let app = apps[index % apps.count]
        try database.moments.insert(
            makeMoment(
                text,
                app: app.0,
                bundleID: app.1,
                title: "Page \(index)",
                url: index % 7 == 0 ? "https://bank.example/\(index)" : nil,
                at: at(minute).timeIntervalSince1970
            )
        )
        _ = try database.transcripts.insert(
            TranscriptRecord(
                stream: index.isMultiple(of: 2) ? .mic : .system,
                startedAt: at(minute),
                endedAt: at(minute).addingTimeInterval(30),
                speaker: index.isMultiple(of: 3) ? "Speaker 1" : nil,
                text: text
            )
        )
    }
    return database
}

private struct Probe: Sendable {
    let query: String
    var phrase = false
    var limit = 20
    var app: String?
    var since: Date?
    var until: Date?
    var speaker: String?
}

private let probes: [Probe] = [
    Probe(query: "harbor"),
    Probe(query: "harbor", limit: 3),
    Probe(query: "harbor ledger", limit: 50),
    Probe(query: "zephyrine"),
    Probe(query: "harbor ledger quartz", phrase: true),
    Probe(query: "ledger harbor", phrase: true),
    Probe(query: "cafe"),
    Probe(query: "NAIVE resume"),
    Probe(query: "angstrom"),
    Probe(query: "led*"),
    Probe(query: "qua*", limit: 4),
    Probe(query: "lantern", app: "Mail"),
    Probe(query: "lan*", app: "com.apple.Notes"),
    Probe(query: "meadow", since: at(3), until: at(5)),
    Probe(query: "orb*", since: at(6)),
    Probe(query: "orbit", until: at(2), speaker: "speaker 1"),
    Probe(query: ""),
    Probe(query: "***"),
    Probe(query: "\"\""),
    Probe(query: "absentword"),
]

private func screen(_ store: MomentStore, _ probe: Probe, snippets: Bool?) throws -> [SearchHit] {
    guard let snippets else {
        return try store.search(
            probe.query,
            limit: probe.limit,
            app: probe.app,
            since: probe.since,
            until: probe.until,
            mentioning: [],
            phrase: probe.phrase
        )
    }
    return try store.search(
        probe.query,
        limit: probe.limit,
        app: probe.app,
        since: probe.since,
        until: probe.until,
        mentioning: [],
        phrase: probe.phrase,
        snippets: snippets
    )
}

private func speech(_ store: TranscriptStore, _ probe: Probe, snippets: Bool?) throws
    -> [TranscriptHit]
{
    guard let snippets else {
        return try store.search(
            probe.query,
            limit: probe.limit,
            since: probe.since,
            until: probe.until,
            speaker: probe.speaker,
            phrase: probe.phrase
        )
    }
    return try store.search(
        probe.query,
        limit: probe.limit,
        since: probe.since,
        until: probe.until,
        speaker: probe.speaker,
        phrase: probe.phrase,
        snippets: snippets
    )
}

@Test(arguments: 1...6) func skippingExcerptsKeepsTheSameScreenRecordsInOrder(seed: UInt64) throws {
    let database = try seeded(seed)
    for store in [database.moments, database.hiding(hidden).moments] {
        for probe in probes {
            let usual = try screen(store, probe, snippets: nil)
            let marked = try screen(store, probe, snippets: true)
            let bare = try screen(store, probe, snippets: false)
            #expect(bare.map(\.moment) == usual.map(\.moment), "\(probe.query)")
            #expect(marked.map(\.moment) == usual.map(\.moment), "\(probe.query)")
            #expect(marked.map(\.snippet) == usual.map(\.snippet), "\(probe.query)")
            #expect(bare.allSatisfy { $0.snippet.isEmpty }, "\(probe.query)")
            if !probe.phrase, !usual.isEmpty {
                #expect(
                    usual.allSatisfy { $0.snippet.contains(MomentStore.highlightStart) },
                    "\(probe.query)"
                )
            }
            if !probe.phrase, probe.app == nil, probe.since == nil, probe.until == nil {
                let open = try store.search(probe.query, limit: probe.limit)
                #expect(open.map(\.moment) == usual.map(\.moment), "\(probe.query)")
                #expect(open.map(\.snippet) == usual.map(\.snippet), "\(probe.query)")
            }
        }
    }
}

@Test(arguments: 1...6) func skippingExcerptsKeepsTheSameSpeechRecordsInOrder(seed: UInt64) throws {
    let database = try seeded(seed)
    let store = database.transcripts
    for probe in probes {
        let usual = try speech(store, probe, snippets: nil)
        let marked = try speech(store, probe, snippets: true)
        let bare = try speech(store, probe, snippets: false)
        #expect(bare.map(\.record) == usual.map(\.record), "\(probe.query)")
        #expect(marked.map(\.record) == usual.map(\.record), "\(probe.query)")
        #expect(marked.map(\.snippet) == usual.map(\.snippet), "\(probe.query)")
        #expect(bare.allSatisfy { $0.snippet.isEmpty }, "\(probe.query)")
        if !probe.phrase, !usual.isEmpty {
            #expect(
                usual.allSatisfy { $0.snippet.contains(MomentStore.highlightStart) },
                "\(probe.query)"
            )
        }
    }
}

@Test func skippingExcerptsStillLeavesOutHiddenAndDeletedRecords() throws {
    let database = try seeded(11)
    let shared = database.hiding(hidden).moments
    let bare = try shared.search("harbor", limit: 100, phrase: false, snippets: false)
    #expect(!bare.isEmpty)
    #expect(bare.allSatisfy { $0.moment.bundleID != "com.example.Vault" })
    #expect(bare.allSatisfy { $0.moment.url?.contains("bank.example") != true })
    _ = try database.moments.delete(from: at(0), to: at(6))
    _ = try database.transcripts.delete(from: at(0), to: at(6))
    let left = try database.moments.search("harbor", limit: 100, phrase: false, snippets: false)
    let usual = try database.moments.search("harbor", limit: 100)
    #expect(!left.isEmpty && left.allSatisfy { $0.moment.timestamp >= at(6) })
    #expect(left.map(\.moment) == usual.map(\.moment))
    let spoken = try database.transcripts.search(
        "harbor",
        limit: 100,
        phrase: false,
        snippets: false
    )
    let heard = try database.transcripts.search("harbor", limit: 100)
    #expect(!spoken.isEmpty && spoken.allSatisfy { $0.record.startedAt >= at(6) })
    #expect(spoken.map(\.record) == heard.map(\.record))
}
