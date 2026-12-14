import Foundation
import RecallCore
import RecallKit

struct MCPTools: Sendable {
    let queries: RecallQueries?
    let dataFolder: String
    var pagePort = ServerSettings.defaultPort

    static func nothingRecorded(in folder: String) -> String {
        "Recall had not recorded anything in \(quoted(folder)) when this server started, and "
            + "this server does not check again. Open Recall.app and let it record, then start a "
            + "new session so this server can read the history. If Recall.app records to another "
            + "folder, set RECALL_DATA_DIR to that folder."
    }

    static func quoted(_ text: String) -> String {
        let shown = text.unicodeScalars.map { scalar in
            switch scalar.properties.generalCategory {
            case .control, .lineSeparator, .paragraphSeparator:
                return "\\u{\(String(scalar.value, radix: 16, uppercase: true))}"
            default:
                return String(scalar)
            }
        }
        return "\"" + shown.joined() + "\""
    }

    static let names = [
        "search", "get_timeline", "get_transcript", "get_digest", "get_web_searches",
        "get_recent_activity", "get_current_context", "get_recent_errors",
    ]

    func call(_ name: String, arguments: [String: JSONValue]) async -> JSONValue {
        guard let queries else { return Self.errorResult(Self.nothingRecorded(in: dataFolder)) }
        var arguments = arguments
        let format = name == "search" ? arguments.removeValue(forKey: "format") : nil
        do {
            let parameters = QueryParameters(try Self.strings(from: arguments))
            switch name {
            case "search":
                let reply = try await queries.search(parameters, answerLines: true)
                let preview = arguments["limit"] == nil
                switch format {
                case nil, .some(.string("json")):
                    let links = reply.results.map { link($0.startedAt) }
                    return try Self.result(reply, previewSearch: preview, links: links)
                case .some(.string("lines")):
                    let text = MCPSearchLines.text(reply, preview: preview, pagePort: pagePort)
                    return Self.content(text)
                default: throw APIError.badRequest("format must be json or lines.")
                }
            case "get_timeline":
                let page = try queries.timeline(parameters)
                let links = page.entries.map { link($0.startedAt) }
                return try Self.result(page, links: links, in: "entries")
            case "get_transcript": return try Self.result(queries.transcript(parameters))
            case "get_web_searches": return try Self.result(queries.webSearches(parameters))
            case "get_recent_activity":
                let note = try queries.recentActivityNote(parameters, pagePort: pagePort)
                return Self.textResult(note)
            case "get_current_context":
                return try Self.textResult(queries.currentContext(parameters))
            case "get_recent_errors":
                return try Self.textResult(queries.recentErrors(parameters))
            default: return try Self.result(queries.digest(parameters))
            }
        } catch let error as APIError {
            return Self.errorResult(error.message)
        } catch {
            return Self.errorResult("\(error)")
        }
    }

    static func strings(from arguments: [String: JSONValue]) throws -> [String: String] {
        try arguments.mapValues { value in
            switch value {
            case .string(let text): return text
            case .integer(let number): return String(number)
            case .number(let number): return String(number)
            case .bool(let flag): return String(flag)
            default: throw APIError.badRequest("Arguments must be strings or numbers.")
            }
        }
    }

    private static let redactor = Redactor()

    func link(_ date: Date) -> String {
        SearchPageLink.at(date, port: pagePort)
    }

    private static func result(
        _ value: some Encodable,
        previewSearch: Bool = false,
        links: [String] = [],
        in key: String = "results"
    ) throws -> JSONValue {
        let data = try ServerJSON.encoder.encode(value)
        let plain = masked(try JSONDecoder().decode(JSONValue.self, from: data))
        let answer = linked(plain, links: links, in: key)
        let encoded =
            try previewSearch ? MCPSearchPreview.encode(answer) : ServerJSON.encoder.encode(answer)
        return content(String(decoding: encoded, as: UTF8.self))
    }

    static func linked(_ value: JSONValue, links: [String], in key: String) -> JSONValue {
        guard !links.isEmpty, var fields = value.objectValue,
            case .array(let items) = fields[key], items.count == links.count
        else { return value }
        fields[key] = .array(
            zip(items, links).map { item, link in
                guard var entry = item.objectValue else { return item }
                entry["link"] = .string(link)
                return .object(entry)
            }
        )
        return .object(fields)
    }

    private static func textResult(_ text: String) -> JSONValue {
        content(outgoing(text))
    }

    static func content(_ text: String) -> JSONValue {
        .object(["content": .array([.object(["type": "text", "text": .string(text)])])])
    }

    static func outgoing(_ text: String, isURL: Bool = false) -> String {
        let shown = visible(text)
        return isURL ? redactor.redactURL(shown) : redactor.redact(shown)
    }

    static func masked(_ value: JSONValue, key: String? = nil) -> JSONValue {
        switch value {
        case .string(let text): .string(outgoing(text, isURL: key == "url"))
        case .array(let items): .array(items.map { masked($0, key: key) })
        case .object(let fields):
            .object(Dictionary(uniqueKeysWithValues: fields.map { ($0, masked($1, key: $0)) }))
        default: value
        }
    }

    static func visible(_ text: String) -> String {
        String(String.UnicodeScalarView(text.unicodeScalars.filter { !isHidden($0) }))
    }

    private static func isHidden(_ scalar: Unicode.Scalar) -> Bool {
        let value = scalar.value
        return scalar.properties.isBidiControl || (0x80...0x9F).contains(value)
            || (0xE0000...0xE007F).contains(value) || (0xE0100...0xE01EF).contains(value)
            || (0x2060...0x2064).contains(value)
            || [0x00AD, 0x034F, 0x180E, 0x200B, 0x3164, 0xFEFF].contains(value)
    }

    static func errorResult(_ message: String) -> JSONValue {
        .object([
            "content": .array([.object(["type": "text", "text": .string(message)])]),
            "isError": .bool(true),
        ])
    }

    static let definitions: [JSONValue] = [
        tool(
            "search",
            "Find moments of screen text and speech by words and by meaning. "
                + "Best matches first. A screen match shows the line that best matches "
                + "the words, with the lines around it.",
            properties: [
                "q": text("What to look for, in words or as a question."),
                "mode": choice(
                    "hybrid (the default) mixes exact words and meaning. keyword finds only "
                        + "the exact words. meaning finds related ideas once the model is ready.",
                    SearchMode.allCases.map(\.rawValue)
                ),
                "kind": choice("screen, audio, or all (the default).", ["screen", "audio", "all"]),
                "app": text("Only screen text from this app, by name or bundle ID."),
                "speaker": text("Only speech with this speaker label."),
                "since": text("From this time onward, e.g. 2h."),
                "until": text("Before this time, e.g. 30m."),
                "limit": count("Omit for a preview. Set 20 for full results, max 100."),
                "format": choice(
                    "json (the default) or lines: one line per match with time, app, title "
                        + "and snippet, in the same order.",
                    ["json", "lines"]
                ),
                "cwd": text(
                    "Your working directory. Only screen text from windows whose title or web "
                        + "address names its project (the git repo's folder or remote name), "
                        + "and no speech."
                ),
            ],
            required: ["q"]
        ),
        tool(
            "get_timeline",
            "Screen text and speech, newest first. Defaults to the last hour. "
                + "When hasMore is true, pass nextUntil as until to read further back.",
            properties: [
                "since": text("Start time (like 2h). Defaults to one hour before until."),
                "until": text("End time (like 30m). Defaults to now."),
                "limit": count("Default 30 entries, max 1000."),
            ]
        ),
        tool(
            "get_transcript",
            "What was said, in time order, with speaker labels. Defaults to the last hour. "
                + "A page holds about 6 KB of entries; when hasMore is true, "
                + "pass nextSince as since to read on. For the latest talk, use a short since "
                + "such as 15m.",
            properties: [
                "since": text("Start time (like 2h). Defaults to one hour before until."),
                "until": text("End time (like 30m). Defaults to now."),
                "speaker": text("Only this speaker label."),
                "limit": count("Default 500 segments, max 2000."),
            ]
        ),
        tool(
            "get_digest",
            "A short summary of one day: the written digest when there is one, otherwise "
                + "a recap of that day's apps, windows and searches, without screen text.",
            properties: ["date": text("The day, like 2026-11-28, today or yesterday.")],
            required: ["date"]
        ),
        tool(
            "get_web_searches",
            "What the user typed into web searches (Google, YouTube, GitHub and others), "
                + "newest first, each search once at the time it was first made. "
                + "Defaults to the last 24 hours. "
                + "Call it to learn what the user has been looking into.",
            properties: [
                "since": text("Start time (like 2h). Defaults to 24 hours before until."),
                "until": text("End time (like 30m). Defaults to now."),
                "limit": count("Default 20 searches, max 100."),
            ]
        ),
        tool(
            "get_recent_activity",
            "A plain-text list of the apps, windows and web pages the user had in front, "
                + "most recent first, one line per window with first and last seen, "
                + "and no screen text. "
                + "Defaults to the last 2 hours. Use it to look further back than "
                + "get_current_context, then search or read the timeline for detail.",
            properties: [
                "since": text("Start time (like 2h). Defaults to 2 hours before until."),
                "until": text("End time (like 30m). Defaults to now."),
                "limit": count("Default 20 windows, max 100."),
                "cwd": text(
                    "Your working directory. Only windows whose title or web address "
                        + "names its project (the git repo's folder or remote name), such as "
                        + "the repo's pull requests or docs."
                ),
            ]
        ),
        tool(
            "get_current_context",
            "Call this first. A Recall session-start note in context is this result at the "
                + "time it names: use it instead of this call only for the user's first "
                + "message, and call this for later questions. "
                + "A short plain-text note, at most 1.3 KB: the last 3 work sessions "
                + "of the past 4 hours (or of the last day with activity), the top 3 topics "
                + "the user searched for in the last 3 days, then the apps, windows, "
                + "web pages and web searches of the last 30 minutes, newest first, "
                + "without screen text. Takes no arguments.",
            properties: [:]
        ),
        tool(
            "get_recent_errors",
            "Error lines the user saw on screen, newest first, one line each: compiler and "
                + "crash errors, exceptions, npm errors, and 4xx or 5xx page titles. "
                + "Under each error, up to 2 web searches the user made within 10 minutes "
                + "after first seeing it, and the web page they read longest in those "
                + "10 minutes, which often holds the fix. "
                + "Defaults to the last 2 hours. Call it when the user is debugging.",
            properties: [
                "since": text("Start time (like 2h). Defaults to 2 hours before until."),
                "until": text("End time (like 30m). Defaults to now."),
                "limit": count("Default 5 lines, max 20."),
            ]
        ),
    ]

    static func tool(
        _ name: String,
        _ description: String,
        properties: [String: JSONValue],
        required: [String] = [],
        readOnly: Bool = true
    ) -> JSONValue {
        .object([
            "name": .string(name),
            "description": .string(description),
            "inputSchema": .object([
                "type": "object",
                "properties": .object(properties),
                "required": .array(required.map(JSONValue.string)),
                "additionalProperties": .bool(false),
            ]),
            "annotations": .object(["readOnlyHint": .bool(readOnly), "openWorldHint": .bool(false)]
            ),
        ])
    }

    private static func text(_ description: String) -> JSONValue {
        .object(["type": "string", "description": .string(description)])
    }

    private static func count(_ description: String) -> JSONValue {
        .object(["type": "integer", "minimum": .integer(1), "description": .string(description)])
    }

    private static func choice(_ description: String, _ options: [String]) -> JSONValue {
        .object([
            "type": "string",
            "enum": .array(options.map(JSONValue.string)),
            "description": .string(description),
        ])
    }
}

extension JSONValue: ExpressibleByStringLiteral {
    public init(stringLiteral value: String) {
        self = .string(value)
    }
}
