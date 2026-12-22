import CryptoKit
import Darwin
import Foundation
import RecallCore
import RecallEmbeddings
import RecallServer
import RecallStorage
import RecallTestSupport
import Testing
import os

@testable import RecallApp
@testable import RecallKit

private struct CostWeek: Decodable {
    struct Screen: Decodable {
        let app, title, text: String
        let url: String?
        let at, until: TimeInterval
    }

    struct Speech: Decodable {
        let speaker, text: String
        let stream: AudioStream
        let at, end: TimeInterval
    }

    struct Question: Decodable {
        let q: String
    }

    let screens: [Screen]
    let speech: [Speech]
    let questions: [Question]
}

private struct CostVectors: EmbeddingEngine {
    struct Missing: Error {}

    let modelID: String
    let dimensions: Int
    let maxCharacters: Int
    let vectors: [Data: Data]

    func prepare() async throws {}

    func embed(_ texts: [String], as purpose: EmbeddingPurpose) async throws -> [[Float]] {
        try texts.map { text in
            let key = SHA256.hash(data: Data((purpose.rawValue + "\n" + text).utf8)).prefix(16)
            guard let stored = vectors[Data(key)] else { throw Missing() }
            return VectorMath.normalized(stored.map { Float(Int8(bitPattern: $0)) })
        }
    }
}

private func footprint() -> Double {
    var info = task_vm_info_data_t()
    var count = mach_msg_type_number_t(
        MemoryLayout<task_vm_info_data_t>.size / MemoryLayout<natural_t>.size
    )
    let result = withUnsafeMutablePointer(to: &info) { pointer in
        pointer.withMemoryRebound(to: integer_t.self, capacity: Int(count)) {
            task_info(mach_task_self_, task_flavor_t(TASK_VM_INFO), $0, &count)
        }
    }
    return result == KERN_SUCCESS ? Double(info.phys_footprint) / 1_048_576 : 0
}

@Test(.enabled(if: ProcessInfo.processInfo.environment["RECALL_SEARCH_COST"] != nil))
func generatedSearchCost() async throws {
    let environment = ProcessInfo.processInfo.environment
    let file = URL(fileURLWithPath: try #require(environment["RECALL_SEARCH_COST"]))
    let week = try JSONDecoder().decode(CostWeek.self, from: Data(contentsOf: file))
    let model = EmbeddingModel.bgeSmallEnglish
    let data = try Data(
        contentsOf: URL(fileURLWithPath: try #require(environment["RECALL_SEARCH_WEEK_VECTORS"]))
    )
    var vectors: [Data: Data] = [:]
    for start in stride(from: 0, to: data.count, by: 16 + model.dimensions) {
        vectors[Data(data[start..<start + 16])] =
            Data(data[start + 16..<start + 16 + model.dimensions])
    }
    let engine = CostVectors(
        modelID: model.id,
        dimensions: model.dimensions,
        maxCharacters: model.maxCharacters,
        vectors: vectors
    )
    let test = try PanelSearchFixture()
    defer { test.clean() }
    let database = test.context.database
    for row in week.screens {
        try database.moments.insert(
            Moment(
                timestamp: Date(timeIntervalSince1970: row.at),
                appName: row.app,
                bundleID: "fixture." + row.app,
                windowTitle: row.title,
                url: row.url,
                text: row.text,
                source: .accessibility,
                updatedAt: Date(timeIntervalSince1970: row.until)
            )
        )
    }
    for row in week.speech {
        _ = try database.transcripts.insert(
            TranscriptRecord(
                stream: row.stream,
                startedAt: Date(timeIntervalSince1970: row.at),
                endedAt: Date(timeIntervalSince1970: row.end),
                speaker: row.speaker,
                text: row.text
            )
        )
    }
    let last = try #require(week.screens.map(\.until).max())
    let end = Date(timeIntervalSince1970: last + 7 * 86_400)
    try await EmbeddingIndexer(database: database, engine: engine, battery: .never)
        .indexAll(now: { end })
    let search = ServiceSearch(database: database, engine: engine)
    let panel = PanelSearch(context: test.context, search: search)
    let questions = week.questions.enumerated().filter { $0.offset % 6 == 0 }.map(\.element.q)
    _ = try await panel.results(.init(query: questions[0], limit: 40))
    try await Task.sleep(for: .seconds(1))
    for client in ["panel", "mcp"] {
        let idle = footprint()
        let peak = OSAllocatedUnfairLock(initialState: (value: 0.0, running: true))
        let sampler = Thread {
            while peak.withLock({ $0.running }) {
                let now = footprint()
                peak.withLock { $0.value = max($0.value, now) }
                usleep(1_000)
            }
        }
        sampler.start()
        var times: [Double] = []
        for _ in 0..<2 {
            for question in questions {
                let start = ContinuousClock.now
                if client == "panel" {
                    _ = try await panel.results(.init(query: question, limit: 40))
                } else {
                    var request = SearchRequest(query: question, limit: 10)
                    request.groupsRepeatedSpeech = true
                    _ = try await search.localSearch(request)
                }
                let time = start.duration(to: .now).components
                times.append(Double(time.seconds) * 1_000 + Double(time.attoseconds) / 1e15)
            }
        }
        let highest = peak.withLock { state -> Double in
            state.running = false
            return state.value
        }
        times.sort()
        let numbers = [times[times.count / 2], times[times.count * 95 / 100], idle, highest]
        let shown = numbers.map { String(format: "%.1f", $0) }
        print(
            "COST \(client) searches \(times.count) ms \(shown[0]) p95 \(shown[1])",
            "MB before \(shown[2]) peak \(shown[3])"
        )
    }
}
