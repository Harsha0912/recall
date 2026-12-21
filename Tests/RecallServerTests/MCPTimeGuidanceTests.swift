import Foundation
import Testing

@testable import RecallServer

@Test func historyToolsShowUsableTimeExamplesWithoutServerInstructions() throws {
    let examples = ["since": "2h", "until": "30m"]
    let now = Date(timeIntervalSince1970: 1_800_000_000)
    let range = try QueryParameters(examples, now: now).timeRange(defaultSpan: 3600)
    #expect(range.since == now.addingTimeInterval(-7200))
    #expect(range.until == now.addingTimeInterval(-1800))

    var names = Set<String>()
    for tool in MCPTools.definitions {
        let fields = try #require(tool.objectValue)
        let schema = try #require(fields["inputSchema"]?.objectValue)
        let properties = try #require(schema["properties"]?.objectValue)
        guard properties["since"] != nil || properties["until"] != nil else { continue }
        let name = try #require(fields["name"]?.stringValue)
        names.insert(name)
        for (key, example) in examples {
            let field = try #require(properties[key]?.objectValue)
            let description = try #require(field["description"]?.stringValue)
            #expect(description.contains(example), "\(name).\(key)")
        }
    }
    #expect(
        names == [
            "search", "ask", "get_timeline", "get_transcript", "get_web_searches",
            "get_recent_activity", "get_recent_errors", "get_open_threads",
        ]
    )
}

@Test func webSearchSchemaExplainsHowToRetrieveUnshortenedQueries() throws {
    let tool = try #require(
        MCPTools.definitions.first { $0.objectValue?["name"]?.stringValue == "get_web_searches" }
    )
    let schema = try #require(tool.objectValue?["inputSchema"]?.objectValue)
    let properties = try #require(schema["properties"]?.objectValue)
    let hint = try #require(properties["limit"]?.objectValue?["description"]?.stringValue)
    #expect(hint.contains("4000 bytes"))
    #expect(hint.contains("limit=20"))
    #expect(hint.contains("masked"))
}

@Test func historyInstructionsExplainRelativeAndLocalClockTimes() {
    let instructions = MCPServer.instructions(timeZone: .current)
    for example in ["ISO 8601", "30m", "2h", "3d ago", "14:05"] {
        #expect(instructions.contains(example))
    }
    #expect(instructions.contains("latest occurrence in the user's time zone"))
}
