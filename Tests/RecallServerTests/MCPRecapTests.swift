import Foundation
import RecallCore
import RecallKit
import RecallStorage
import RecallTestSupport
import Testing

@testable import RecallServer

private struct RecapExchange: Encodable {
    let dayNumber: Int
    let date: String
    let request: JSONValue
    let response: JSONValue
}

private let outside = "OutsideSyntheticRecapInterval"

@Test(.enabled(if: ProcessInfo.processInfo.environment["RECALL_MCP_RECAP"] == "1"))
func syntheticMCPRecap() async throws {
    try #require(MCPRecapDay.cases.count == 10)
    var exchanges: [RecapExchange] = []
    for (index, day) in MCPRecapDay.cases.enumerated() {
        let pages = try await day.readPages(number: index + 1)
        exchanges.append(contentsOf: pages)
    }
    for exchange in exchanges {
        let data = try ServerJSON.encoder.encode(exchange)
        print("MCP_RECAP " + String(decoding: data, as: UTF8.self))
    }
}

extension MCPRecapDay {
    fileprivate func readPages(number: Int) async throws -> [RecapExchange] {
        let folder = temporaryFolder("recap")
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: false)
        defer { try? FileManager.default.removeItem(at: folder) }
        let database = try RecallDatabase.open(in: folder, keyStore: InMemoryKeyStore())
        let start = try Date(day + "T00:00:00Z", strategy: .iso8601)
        let end = start.addingTimeInterval(86_400)
        try seed(database, start: start, end: end)
        let server = MCPServer(
            queries: RecallQueries(
                database: database,
                searcher: ServiceSearch(database: database, engine: nil),
                control: RecordingControl(dataDirectory: folder),
                dataDirectory: folder
            )
        )
        let limit = 4
        var until = end
        var entries: [RecordEntry] = []
        var exchanges: [RecapExchange] = []
        for pageNumber in 1...6 {
            let arguments: JSONValue = .object([
                "since": .string(start.ISO8601Format()), "until": .string(until.ISO8601Format()),
                "limit": .integer(limit),
            ])
            try #require(try ServerJSON.encoder.encode(arguments).count <= 128)
            let request = JSONValue.object([
                "jsonrpc": .string("2.0"), "id": .integer(pageNumber),
                "method": .string("tools/call"),
                "params": .object(["name": .string("get_timeline"), "arguments": arguments]),
            ])
            let reply = await server.handle(try ServerJSON.encoder.encode(request))
            let bytes = try #require(reply)
            try #require(!String(decoding: bytes, as: UTF8.self).contains(outside))
            let decoder = JSONDecoder()
            decoder.dateDecodingStrategy = .iso8601
            let response = try decoder.decode(JSONValue.self, from: bytes)
            try #require(response.objectValue?["id"] == .integer(pageNumber))
            let result = try #require(response.objectValue?["result"]?.objectValue)
            try #require(result["isError"] != .bool(true))
            guard case .array(let content) = result["content"], content.count == 1 else {
                throw RecapError.unexpectedContent
            }
            let text = try #require(content[0].objectValue?["text"]?.stringValue)
            let page = try decoder.decode(TimelinePage.self, from: Data(text.utf8))
            try #require((1...limit).contains(page.entries.count))
            try #require(page.entries.allSatisfy { $0.startedAt >= start && $0.startedAt < until })
            entries += page.entries
            exchanges.append(
                RecapExchange(dayNumber: number, date: day, request: request, response: response)
            )
            if !page.hasMore {
                try #require(page.nextUntil == nil)
                try verify(entries, start: start)
                return exchanges
            }
            let next = try #require(page.nextUntil)
            try #require(next > start && next < until)
            until = next
        }
        throw RecapError.pageBudgetExceeded
    }

    private func seed(_ database: RecallDatabase, start: Date, end: Date) throws {
        func screen(_ time: Date, app: String, title: String) throws {
            try database.moments.insert(
                Moment(
                    timestamp: time,
                    appName: app,
                    bundleID: "com.example.\(app.lowercased())",
                    windowTitle: title,
                    text: "made up screen text",
                    source: .accessibility
                )
            )
        }
        func audio(_ time: Date, speaker: String, text: String) throws {
            try database.transcripts.insert(
                TranscriptRecord(
                    stream: speaker == "Me" ? .mic : .system,
                    startedAt: time,
                    endedAt: time.addingTimeInterval(5),
                    speaker: speaker,
                    text: text
                )
            )
        }
        for window in windows {
            let time = start.addingTimeInterval(Double(window.hour * 3600 + window.minute * 60))
            try screen(time, app: window.app, title: window.title)
        }
        for line in speech {
            let time = start.addingTimeInterval(Double(line.hour * 3600 + line.minute * 60))
            try audio(time, speaker: line.speaker, text: line.text)
        }
        for time in [start.addingTimeInterval(-5), end] {
            try screen(time, app: outside, title: outside)
            try audio(time, speaker: outside, text: outside)
        }
    }

    private func verify(_ entries: [RecordEntry], start: Date) throws {
        try #require(entries.count == windows.count + speech.count)
        for (newer, older) in zip(entries, entries.dropFirst()) {
            try #require(newer.startedAt > older.startedAt)
        }
        for entry in entries {
            let offset = entry.startedAt.timeIntervalSince(start)
            try #require(entry.truncated != true)
            switch entry.kind {
            case .screen:
                let window = try #require(
                    windows.first { Double($0.hour * 3600 + $0.minute * 60) == offset }
                )
                try #require(entry.app == window.app && entry.windowTitle == window.title)
                try #require(entry.text == "made up screen text" && entry.speaker == nil)
            case .audio:
                let line = try #require(
                    speech.first { Double($0.hour * 3600 + $0.minute * 60) == offset }
                )
                try #require(entry.speaker == line.speaker && entry.text == line.text)
                try #require(entry.stream == (line.speaker == "Me" ? "mic" : "system"))
                try #require(entry.endedAt == entry.startedAt.addingTimeInterval(5))
            }
        }
    }
}

private enum RecapError: Error {
    case unexpectedContent, pageBudgetExceeded
}
