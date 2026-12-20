import Darwin
import Foundation
import RecallCore
import RecallKit
import RecallStorage
import Testing

@testable import RecallServer

private enum SearchLoopFailure: Error {
    case directory, fixture, input, output, timeout, request(Int), response(Int)
}

private struct FixtureSearch: SearchProviding {
    static let refusal = "Generated speech search is disabled."
    let database: RecallDatabase
    let speechEnabled: Bool
    let supportedModes: [SearchMode] = [.keyword]

    func reading(_ database: RecallDatabase) -> any SearchProviding {
        FixtureSearch(database: database, speechEnabled: speechEnabled)
    }

    func search(_ request: SearchRequest) async throws -> SearchReply {
        guard request.kind == .screen || speechEnabled else {
            throw APIError(status: 403, code: "speech_disabled", message: Self.refusal)
        }
        return try await ServiceSearch(database: database, engine: nil).search(request)
    }
}

private struct SearchCase: Encodable {
    let name: String
    let arguments: [String: JSONValue]
    let hits: Int
    let isError: Bool
    let contains: [String]
    let absent: [String]

    init(
        _ name: String,
        _ q: String,
        kind: String = "screen",
        hits: Int = 1,
        isError: Bool = false,
        contains: [String] = [],
        absent: [String] = []
    ) {
        self.name = name
        arguments = [
            "q": .string(q), "kind": .string(kind), "mode": "keyword", "limit": .integer(5),
        ]
        self.hits = hits
        self.isError = isError
        self.contains = contains
        self.absent = absent
    }

    func matches(_ result: [String: JSONValue]) -> Bool {
        guard (result["isError"] == .bool(true)) == isError,
            case .array(let blocks)? = result["content"], blocks.count == 1,
            let text = blocks.first?.objectValue?["text"]?.stringValue,
            contains.allSatisfy({ text.contains($0) }),
            !absent.contains(where: { text.contains($0) })
        else { return false }
        if isError { return text == FixtureSearch.refusal }
        let decoder = JSONDecoder()
        decoder.dateDecodingStrategy = .iso8601
        guard let reply = try? decoder.decode(SearchReply.self, from: Data(text.utf8)) else {
            return false
        }
        return reply.mode == .keyword && reply.results.count == hits
            && reply.results.allSatisfy { $0.kind.rawValue == arguments["kind"]?.stringValue }
    }
}

private struct SearchManifest: Encodable {
    let synthetic = true
    let model = false
    let grant = false
    let speechEnabled: Bool
    let queries: [SearchCase]

    init(speechEnabled: Bool) {
        self.speechEnabled = speechEnabled
        queries = [
            SearchCase("screen", "checkout", contains: ["retry queue"], absent: ["cobalt"]),
            SearchCase("masked", "migration", contains: ["[REDACTED:"], absent: ["demo7kx9pq"]),
            SearchCase("excluded", "cobalt", hits: 0, absent: ["cobalt", "Vault"]),
            SearchCase("speechOnly", "windward", hits: 0, absent: ["windward", "Thursday"]),
            SearchCase(
                "speech",
                "windward",
                kind: "audio",
                hits: speechEnabled ? 1 : 0,
                isError: !speechEnabled,
                contains: speechEnabled ? ["Thursday"] : [FixtureSearch.refusal],
                absent: speechEnabled ? [] : ["windward", "Thursday"]
            ),
        ]
    }

    func server(in folder: URL) async throws -> MCPServer {
        let database = try RecallDatabase.open(in: folder, keyStore: InMemoryKeyStore())
        let start = Date(timeIntervalSince1970: 1_735_689_600)
        let rows = [
            ("Editor", "Checkout failure", "Fix the checkout retry queue before release."),
            ("Notes", "Release plan", "Test migration on staging. password: demo7kx9pq"),
            ("Vault", "Private checklist", "Keep the cobalt checkout plan private."),
        ]
        for (index, row) in rows.enumerated() {
            let (app, title, text) = row
            try database.moments.insert(
                Moment(
                    timestamp: start + Double(index * 60),
                    appName: app,
                    bundleID: "example.\(app)",
                    windowTitle: title,
                    text: text,
                    source: .accessibility
                )
            )
        }
        try database.transcripts.insert(
            TranscriptRecord(
                stream: .system,
                startedAt: start + 180,
                endedAt: start + 186,
                speaker: "Speaker 1",
                text: "Reschedule the windward review for Thursday."
            )
        )
        let raw = ServiceSearch(database: database, engine: nil)
        let controls: [(String, SearchKind, String)] = [
            ("cobalt", .screen, "private"),
            ("migration", .screen, "demo7kx9pq"),
            ("windward", .audio, "Thursday"),
        ]
        for (word, kind, marker) in controls {
            let reply = try await raw.search(SearchRequest(query: word, mode: .keyword, kind: kind))
            guard reply.results.count == 1, reply.results.first?.snippet.contains(marker) == true
            else { throw SearchLoopFailure.fixture }
        }
        let shared = database.hiding(ShareFilter(bundleIDs: ["example.Vault"]))
        return MCPServer(
            queries: RecallQueries(
                database: shared,
                searcher: FixtureSearch(database: shared, speechEnabled: speechEnabled),
                control: RecordingControl(dataDirectory: folder),
                dataDirectory: folder
            )
        )
    }

    func handle(_ data: Data, index: Int, server: MCPServer) async throws -> Data {
        guard let fields = try? JSONDecoder().decode(JSONValue.self, from: data).objectValue,
            fields.keys.allSatisfy({ ["jsonrpc", "method", "params", "id"].contains($0) }),
            fields["jsonrpc"] == "2.0", let id = fields["id"],
            fields["params"] == nil || fields["params"]?.objectValue != nil
        else { throw SearchLoopFailure.request(index) }
        switch id {
        case .integer: break
        case .string(let value) where value.utf8.count <= 128: break
        default: throw SearchLoopFailure.request(index)
        }
        let query: SearchCase?
        switch fields["method"]?.stringValue {
        case "initialize", "tools/list":
            query = nil
        case "tools/call":
            guard let params = fields["params"]?.objectValue, params["name"] == "search",
                params.keys.allSatisfy({ ["name", "arguments", "_meta"].contains($0) }),
                params["_meta"] == nil || params["_meta"]?.objectValue != nil,
                let args = params["arguments"]?.objectValue,
                let match = queries.first(where: { $0.arguments == args })
            else { throw SearchLoopFailure.request(index) }
            query = match
        default: throw SearchLoopFailure.request(index)
        }
        guard let response = await server.handle(data), response.count <= 65_536,
            let reply = try? JSONDecoder().decode(JSONValue.self, from: response).objectValue,
            reply["id"] == id, reply["jsonrpc"] == "2.0", let result = reply["result"]?.objectValue,
            query?.matches(result) != false
        else { throw SearchLoopFailure.response(index) }
        return response
    }
}

private struct SearchExchange {
    let folder: Int32
    let deadline = ContinuousClock.now + .seconds(120)

    init() throws {
        guard let path = ProcessInfo.processInfo.environment["RECALL_GENERATED_SEARCH_LOOP"],
            path.wholeMatch(of: #/(/private/tmp/recall-search-[a-f0-9]{16})/#) != nil
        else { throw SearchLoopFailure.directory }
        let fd = open(path, O_RDONLY | O_DIRECTORY | O_NOFOLLOW_ANY | O_CLOEXEC)
        guard fd >= 0 else { throw SearchLoopFailure.directory }
        var info = stat()
        guard fstat(fd, &info) == 0, info.st_uid == geteuid(), info.st_mode & 0o7777 == 0o700,
            Self.isEmpty(fd)
        else {
            close(fd)
            throw SearchLoopFailure.directory
        }
        folder = fd
    }

    private static func isEmpty(_ fd: Int32) -> Bool {
        let copy = dup(fd)
        guard copy >= 0 else { return false }
        guard let entries = fdopendir(copy) else {
            close(copy)
            return false
        }
        defer { closedir(entries) }
        errno = 0
        while let entry = readdir(entries) {
            let name = withUnsafeBytes(of: &entry.pointee.d_name) {
                String(decoding: $0.prefix { $0 != 0 }, as: UTF8.self)
            }
            if name != "." && name != ".." { return false }
            errno = 0
        }
        return errno == 0
    }

    func stopped() throws -> Bool {
        try Task.checkCancellation()
        guard ContinuousClock.now < deadline else { throw SearchLoopFailure.timeout }
        var info = stat()
        if fstatat(folder, "stop", &info, AT_SYMLINK_NOFOLLOW) == 0 { return true }
        guard errno == ENOENT else { throw SearchLoopFailure.input }
        return false
    }

    func request(_ index: Int) async throws -> Data? {
        while try !stopped() {
            let name = "request-\(index).json"
            let fd = openat(folder, name, O_RDONLY | O_NOFOLLOW | O_NONBLOCK | O_CLOEXEC)
            guard fd >= 0 else {
                guard errno == ENOENT else { throw SearchLoopFailure.input }
                try await Task.sleep(for: .milliseconds(20))
                continue
            }
            defer { close(fd) }
            var info = stat()
            guard fstat(fd, &info) == 0, info.st_mode & S_IFMT == S_IFREG,
                info.st_uid == geteuid(), info.st_mode & 0o7777 == 0o600, info.st_nlink == 1,
                info.st_size > 0, info.st_size <= 4096
            else { throw SearchLoopFailure.input }
            let file = FileHandle(fileDescriptor: fd, closeOnDealloc: false)
            guard let data = try file.read(upToCount: 4097), data.count == Int(info.st_size)
            else { throw SearchLoopFailure.input }
            return data
        }
        return nil
    }

    func publish(_ data: Data, as name: String) throws {
        let temp = ".\(UUID().uuidString)"
        let fd = openat(folder, temp, O_WRONLY | O_CREAT | O_EXCL | O_CLOEXEC | O_NOFOLLOW, 0o600)
        guard fd >= 0 else { throw SearchLoopFailure.output }
        defer { unlinkat(folder, temp, 0) }
        let file = FileHandle(fileDescriptor: fd, closeOnDealloc: true)
        try file.write(contentsOf: data)
        try file.close()
        if try stopped() { return }
        let flags = UInt32(RENAME_EXCL) | UInt32(RENAME_NOFOLLOW_ANY)
        guard renameatx_np(folder, temp, folder, name, flags) == 0
        else { throw SearchLoopFailure.output }
    }
}

struct ProviderNeutralSearchTests {
    @Test(.enabled(if: ProcessInfo.processInfo.environment["RECALL_GENERATED_SEARCH_LOOP"] != nil))
    func providerNeutralSearchLoop() async throws {
        do {
            let exchange = try SearchExchange()
            defer { close(exchange.folder) }
            let library = FileManager.default.temporaryDirectory
                .appendingPathComponent("recall-search-library-\(UUID().uuidString)")
            guard mkdir(library.path, 0o700) == 0 else { throw SearchLoopFailure.directory }
            defer {
                do {
                    try FileManager.default.removeItem(at: library)
                } catch {
                    Issue.record("Generated library cleanup failed")
                }
            }
            let manifest = SearchManifest(
                speechEnabled: ProcessInfo.processInfo.environment["RECALL_GENERATED_SEARCH_SPEECH"]
                    == "1"
            )
            let server = try await manifest.server(in: library)
            try exchange.publish(JSONEncoder().encode(manifest), as: "ready.json")
            for index in 1...64 {
                guard let request = try await exchange.request(index) else { return }
                let reply = try await manifest.handle(request, index: index, server: server)
                try exchange.publish(reply, as: "reply-\(index).json")
            }
        } catch let failure as SearchLoopFailure {
            throw failure
        } catch {
            throw SearchLoopFailure.fixture
        }
    }
}
