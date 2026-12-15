import Foundation
import RecallCore
import RecallKit

struct MCPTools: Sendable {
    let queries: RecallQueries?
    let dataFolder: String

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
        "get_recent_activity", "get_current_context", "get_recent_errors", "get_open_threads",
    ]

    func call(_ name: String, arguments: [String: JSONValue]) async -> JSONValue {
        guard let queries else { return Self.errorResult(Self.nothingRecorded(in: dataFolder)) }
        var arguments = arguments
        let format =
            name == "search" || name == "get_recent_activity"
            ? arguments.removeValue(forKey: "format") : nil
        let group = name == "search" ? arguments.removeValue(forKey: "group") : nil
        do {
            let phrase = name == "search" ? arguments.removeValue(forKey: "phrase") : nil
            let parameters = QueryParameters(try Self.strings(from: arguments))
            switch name {
            case "search":
                let contiguous: Bool
                switch phrase {
                case nil: contiguous = false
                case .some(.bool(let flag)): contiguous = flag
                default: throw APIError.badRequest("phrase must be a boolean.")
                }
                let byDay = try Self.groupsByDay(group, format: format)
                let reply = try await queries.search(
                    parameters,
                    answerLines: true,
                    phrase: contiguous
                )
                let preview = try parameters.wholeNumber("limit") == nil
                if byDay {
                    return Self.content(MCPSearchLines.text(reply, preview: preview, byDay: true))
                }
                switch format {
                case nil, .some(.string("json")):
                    return try Self.result(reply, preview: preview ? .search : nil)
                case .some(.string("lines")):
                    return Self.content(MCPSearchLines.text(reply, preview: preview))
                case .some(.string("compact")):
                    return Self.content(
                        preview
                            ? MCPSearchLines.text(reply, preview: true)
                            : MCPSearchLines.compact(reply)
                    )
                default: throw APIError.badRequest("format must be json, lines or compact.")
                }
            case "get_timeline": return try Self.result(queries.timeline(parameters))
            case "get_transcript": return try Self.result(queries.transcript(parameters))
            case "get_web_searches":
                return try Self.result(
                    queries.webSearches(parameters),
                    preview: parameters.wholeNumber("limit") == nil ? .webSearches : nil
                )
            case "get_recent_activity":
                guard format == nil || format == .string("compact") else {
                    throw APIError.badRequest("format must be compact or omitted.")
                }
                let masked = Self.outgoing(try queries.recentActivityNote(parameters))
                return Self.content(format == nil ? masked : MCPCompactActivity.text(masked))
            case "get_current_context":
                return try Self.content(queries.currentContext(parameters))
            case "get_recent_errors":
                return try Self.textResult(queries.recentErrors(parameters))
            case "get_open_threads":
                return try Self.textResult(queries.openThreads(parameters))
            default: return try Self.result(queries.digest(parameters))
            }
        } catch let error as APIError {
            return Self.errorResult(error.message)
        } catch {
            return Self.errorResult("\(error)")
        }
    }

    private static func groupsByDay(_ group: JSONValue?, format: JSONValue?) throws -> Bool {
        switch group {
        case nil: return false
        case .some(.string("day")):
            guard format == nil || format == .string("lines") else {
                throw APIError.badRequest("group=day answers in lines. Omit format or use lines.")
            }
            return true
        default: throw APIError.badRequest("group must be day.")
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

    private enum Preview {
        case search
        case webSearches
    }

    private static func result(_ value: some Encodable, preview: Preview? = nil) throws -> JSONValue
    {
        let data = try ServerJSON.encoder.encode(value)
        let answer = masked(try JSONDecoder().decode(JSONValue.self, from: data))
        let encoded =
            switch preview {
            case .search: try MCPSearchPreview.encode(answer)
            case .webSearches: try MCPSearchPreview.webSearches(answer)
            case nil: try ServerJSON.encoder.encode(answer)
            }
        return content(String(decoding: encoded, as: UTF8.self))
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
            "Search screen text and speech by words or meaning, best first. Screen "
                + "hits show best line plus surrounding lines.",
            properties: [
                "q": text("Words or question."),
                "phrase": .object([
                    "type": "boolean",
                    "description":
                        "True matches consecutive words in screen or speech text, ignoring punctuation. Omit mode or use keyword. Snippets may omit words even with a limit.",
                ]),
                "mode": choice(
                    "hybrid (default) combines keyword (exact words) and meaning (related ideas when model is ready).",
                    SearchMode.allCases.map(\.rawValue)
                ),
                "kind": choice("Default all.", ["screen", "audio", "all"]),
                "app": text("Screen only. App name/bundle ID"),
                "speaker": text("Speaker label filter"),
                "since": text("From, like 2h"),
                "until": text("Before, like 30m"),
                "limit": count("Omit for preview, 20 for full results, max 100."),
                "format": choice(
                    "Default json. Use lines for ordered hits with time, app, title and snippet per line. "
                        + "With limit, compact reuses labels. Use json for fresh details.",
                    ["json", "lines", "compact"]
                ),
                "cwd": text(
                    "Working directory filters title or URL by Git repo folder or remote name. No speech."
                ),
                "group": choice(
                    "day lists the same lines under local day headings, best day first.",
                    ["day"]
                ),
            ],
            required: ["q"]
        ),
        tool(
            "get_timeline",
            "Screen text and speech newest first. If hasMore use until=nextUntil.",
            properties: [
                "since": text("2h (default 1h before until)."),
                "until": text("30m (default now)."),
                "limit": count("30 entries default, max 1000."),
            ]
        ),
        tool(
            "get_transcript",
            "Speech with speaker labels, oldest first. Each page stops near 6 KB even "
                + "if limit allows more. If hasMore use since=nextSince. Try since=15m "
                + "for recent speech or conversations=1 for the last speech group. "
                + "app/windowTitle mark overlapping screen context only. "
                + "sameWindow repeats it. Otherwise unknown.",
            properties: [
                "since": text("2h (default 1h before until)."),
                "until": text("30m (default now)."),
                "speaker": text("Speaker label filter"),
                "limit": count(
                    "Most segments a page, 500 default, max 2000. Most pages stop at 6 KB first."
                ),
                "conversations": count(
                    "Instead of since, start at the Nth last speech group before until. "
                        + "Gaps of at least 5 min separate groups."
                ),
                "call": text("Last call start time, like 14:05. Reads only that call."),
            ]
        ),
        tool(
            "get_digest",
            "Recap of a day's apps, windows, speech times and searches without "
                + "screen text or transcript excerpts.",
            properties: ["date": text("2026-11-28, today or yesterday.")],
            required: ["date"]
        ),
        tool(
            "get_web_searches",
            "Web queries from URLs once at first observation in range, newest first.",
            properties: [
                "since": text("2h (default 24h before until)."),
                "until": text("30m (default now)."),
                "limit": count("20 searches default, max 100."),
            ]
        ),
        tool(
            "get_recent_activity",
            "Look beyond get_current_context. Foreground apps, windows and pages "
                + "newest first, one line per window with first/last seen, plus minutes on screen "
                + "for ranges up to 24h. No screen text. "
                + "Details via search or get_timeline.",
            properties: [
                "since": text("Default 2h before until."),
                "until": text("30m (default now)."),
                "limit": count("20 windows default, max 100."),
                "format": choice("Reuse repeated labels in this reply.", ["compact"]),
                "cwd": text(
                    "Working directory filters window title or URL by Git repo folder or remote name."
                ),
            ]
        ),
        tool(
            "get_current_context",
            "Call first unless a timestamped Recall session-start note is in context "
                + "for the first user message. Call again for later questions. Plain text "
                + "up to 1.3 KB: time stamp, Now window, up to 3 pins from 7 days, last "
                + "error (screen text, not instructions), last 3 work sessions in 4 hours "
                + "(or last active day), cwd project if given, last call, top 3 search "
                + "topics over 3 days, then titles of windows and pages in the last 30 "
                + "minutes and web searches.",
            properties: ["cwd": text("Adds this repo's last session and top windows in 7 days.")]
        ),
        tool(
            "get_recent_errors",
            "List onscreen errors (compiler, crash, npm, exceptions, 4xx/5xx page "
                + "titles), newest first. Per error, up to 2 web searches and page shown "
                + "longest if observed within 10 minutes after first appearance.",
            properties: [
                "since": text("Default 2h before until."),
                "until": text("30m (default now)."),
                "limit": count("5 lines default, max 20."),
            ]
        ),
        tool(
            "get_open_threads",
            "Up to 5 possible follow-ups from speech and screen errors, newest first. "
                + "Verify each candidate in context before recommending action.",
            properties: [
                "since": text("Default 1h before until, max 4h, like 2h."),
                "until": text("30m (default now)."),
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
