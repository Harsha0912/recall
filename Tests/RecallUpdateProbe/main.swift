import Darwin
import Foundation
import RecallCore
import RecallKit
import RecallServer
import RecallStorage
import RecallTestSupport

private enum Failure: Error {
    case fixture, search, response
}

private func hits(_ reply: SearchReply, query: String) throws -> Int {
    guard reply.mode == .keyword else { throw Failure.search }
    if query == "obsidian" {
        guard reply.results.isEmpty else { throw Failure.search }
    } else {
        guard reply.results.count == 1, let hit = reply.results.first, hit.kind == .screen,
            hit.snippet.replacingOccurrences(of: "**", with: "") == "Marigold itinerary"
        else { throw Failure.search }
    }
    return reply.results.count
}

private func mcpHits(_ server: MCPServer, query: String, mode: String) async throws -> Int {
    let call = """
        {"jsonrpc":"2.0","id":1,"method":"tools/call","params":{
        "name":"search","arguments":{"q":"\(query)","mode":"\(mode)"}}}
        """
    guard let data = await server.handle(Data(call.utf8)),
        let reply = try JSONDecoder().decode(JSONValue.self, from: data).objectValue,
        reply["id"] == .integer(1), let result = reply["result"]?.objectValue,
        case .array(let parts) = result["content"], parts.count == 1,
        let text = parts.first?.objectValue?["text"]?.stringValue
    else { throw Failure.response }
    if result["isError"] == .bool(true) {
        guard mode == "meaning", text.contains("mode=meaning is not available") else {
            throw Failure.response
        }
        return -1
    }
    let decoder = JSONDecoder()
    decoder.dateDecodingStrategy = .iso8601
    return try hits(decoder.decode(SearchReply.self, from: Data(text.utf8)), query: query)
}

private func probe() async throws -> Int32 {
    let bundle = Bundle.main
    let parent = bundle.bundleURL.deletingLastPathComponent()
    guard let id = UUID(uuidString: parent.lastPathComponent) else { throw Failure.fixture }
    let root = try UpdateProbeFixture.root(id: id)
    var executable = stat()
    var expected = stat()
    var located = stat()
    var working = stat()
    guard fstatat(AT_FDCWD, root.path, &expected, AT_SYMLINK_NOFOLLOW_ANY) == 0,
        stat(parent.path, &located) == 0, stat(".", &working) == 0,
        expected.st_dev == located.st_dev, expected.st_ino == located.st_ino,
        expected.st_dev == working.st_dev, expected.st_ino == working.st_ino,
        let path = bundle.executableURL, path.lastPathComponent == "RecallApp",
        lstat(path.path, &executable) == 0, executable.st_mode & S_IFMT == S_IFREG,
        bundle.bundleURL.lastPathComponent == "Fixture.app",
        let revision = bundle.infoDictionary?["RecallRevision"] as? String,
        let mode = bundle.infoDictionary?["ProbeSearchMode"] as? String,
        ["keyword", "meaning"].contains(mode),
        CommandLine.arguments.count == 3, let base = Int(CommandLine.arguments[1]),
        let launch = UUID(uuidString: CommandLine.arguments[2])
    else { throw Failure.fixture }
    let folder = root.appendingPathComponent("history", isDirectory: true)
    let db = try UpdateProbeFixture.open(in: root)
    let timestamp = UpdateProbeFixture.timestamp(base: base)
    var moment = Moment(
        id: launch,
        timestamp: timestamp,
        appName: "Probe",
        bundleID: "fixture.probe",
        windowTitle: "Trial",
        text: "Synthetic launch",
        source: .accessibility
    )
    try db.moments.insert(moment)
    let queries = RecallQueries(
        database: db,
        searcher: ServiceSearch(database: db, engine: nil),
        control: RecordingControl(dataDirectory: folder),
        dataDirectory: folder
    )
    let server = MCPServer(queries: queries)
    var direct = 0
    var mcp = 0
    for query in ["marigold", "obsidian"] {
        let parameters = QueryParameters(["q": query, "mode": "keyword"])
        direct += try hits(await queries.search(parameters), query: query)
        mcp += try await mcpHits(server, query: query, mode: "keyword")
    }
    let required = try await mcpHits(server, query: "itinerary", mode: mode)
    let report: [String: Any] = [
        "pid": getpid(), "inode": executable.st_ino, "launch": launch.uuidString,
        "revision": revision,
        "schema": try db.schemaVersion(), "direct": direct, "mcp": mcp, "required": required,
    ]
    try FileHandle.standardOutput.write(contentsOf: JSONSerialization.data(withJSONObject: report))
    if let line = readLine() {
        guard let end = Int(line), end > base else { throw Failure.fixture }
        moment.updatedAt = UpdateProbeFixture.timestamp(base: end)
        try db.moments.update(moment)
    }
    return required == 1 ? 0 : 1
}

alarm(60)
do {
    exit(try await probe())
} catch {
    exit(2)
}
