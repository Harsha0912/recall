import Foundation
import RecallStorage

enum FindingTool: String, CaseIterable {
    case search = "search_findings"
    case changes = "finding_changes"
    case evidence = "finding_evidence"
    case contribute = "contribute_finding"
    case correct = "correct_finding"

    private var permission: FindingPermission {
        switch self {
        case .search, .changes: .read
        case .evidence: .evidence
        case .contribute, .correct: .contribute
        }
    }

    private var summary: String {
        switch self {
        case .search: "Search previews. Reuse the same query with the next cursor."
        case .changes: "Read changes and deletions. Save the returned cursor to resume."
        case .evidence: "Expand one finding and its source."
        case .contribute: "Add an agent interpretation. Reuse requestID for retries."
        case .correct: "Revise your finding at its current revision. Reuse requestID for retries."
        }
    }

    private var required: [String] {
        switch self {
        case .search: ["q"]
        case .changes: []
        case .evidence: ["id"]
        case .contribute: ["requestID", "sourceID", "text"]
        case .correct: ["requestID", "id", "revision", "text"]
        }
    }

    private var properties: [String: JSONValue] {
        var fields = Dictionary(
            uniqueKeysWithValues: required.map { ($0, JSONValue.object(["type": "string"])) }
        )
        if permission == .read {
            fields["cursor"] = .object(["type": "string"])
            fields["limit"] = .object([
                "type": "integer", "minimum": .integer(1), "maximum": .integer(10),
                "default": .integer(2),
            ])
        }
        if self == .correct {
            fields["revision"] = .object(["type": "integer", "minimum": .integer(1)])
        }
        return fields
    }

    private var definition: JSONValue {
        MCPTools.tool(
            rawValue,
            summary,
            properties: properties,
            required: required,
            readOnly: permission != .contribute
        )
    }

    static func reply(
        to method: String,
        id: JSONValue,
        params: [String: JSONValue],
        session: FindingSession
    ) -> JSONRPCReply {
        let invalid = JSONRPCReply.failure(id: id, code: -32_602, message: "Invalid arguments.")
        switch method {
        case "tools/list":
            guard params.isEmpty else { return invalid }
            let tools = allCases.filter { session.allows($0.permission) }.map(\.definition)
            return .success(id: id, result: .object(["tools": .array(tools)]))
        case "tools/call":
            guard let name = params["name"]?.stringValue,
                let tool = Self(rawValue: name), session.allows(tool.permission)
            else { return invalid }
            do {
                return .success(id: id, result: try tool.call(session, params))
            } catch FindingError.invalid {
                return invalid
            } catch FindingError.conflict {
                return .success(id: id, result: MCPTools.errorResult("Conflicting contribution."))
            } catch {
                return .success(id: id, result: MCPTools.errorResult("Finding unavailable."))
            }
        default:
            return .failure(id: id, code: -32_601, message: "Unknown method.")
        }
    }

    private func call(_ session: FindingSession, _ params: [String: JSONValue]) throws -> JSONValue
    {
        let args = (params["arguments"] ?? .object([:])).objectValue
        func validateArguments() throws {
            let schema = properties
            guard params.keys.allSatisfy({ $0 == "name" || $0 == "arguments" }),
                let args, args.keys.allSatisfy({ schema[$0] != nil })
            else { throw FindingError.invalid }
        }
        func string(_ key: String) throws -> String {
            guard case .string(let value) = args?[key] else { throw FindingError.invalid }
            return value
        }
        func integer(_ key: String) throws -> Int {
            guard case .integer(let value) = args?[key], value > 0 else {
                throw FindingError.invalid
            }
            return value
        }
        switch self {
        case .search, .changes:
            try validateArguments()
            let cursor = args?["cursor"] == nil ? nil : try string("cursor")
            let limit = args?["limit"] == nil ? 2 : try integer("limit")
            if self == .search {
                return try FindingResponse.page(
                    session.search(query: string("q"), cursor: cursor, limit: limit)
                ).render()
            }
            return try FindingResponse.page(session.changes(cursor: cursor, limit: limit)).render()
        case .evidence:
            try validateArguments()
            return try FindingResponse.evidence(session.evidence(id: string("id"))).render()
        case .contribute, .correct:
            let item = try session.write {
                try validateArguments()
                let action: FindingWrite
                if self == .contribute {
                    action = .create(try string("sourceID"))
                } else {
                    action = .correct(try string("id"), try integer("revision"))
                }
                return (try string("requestID"), action, try string("text"))
            }
            return try FindingResponse.receipt(item).render()
        }
    }
}

enum FindingResponse {
    case page(FindingPage)
    case evidence(FindingEvidence)
    case receipt(FindingPreview)

    func render() throws -> JSONValue {
        let result: JSONValue
        switch self {
        case .receipt(let item):
            result = .object(["id": .string(item.id), "revision": .integer(item.revision)])
        case .page(let page):
            result = try redacted(page)
        case .evidence(let evidence):
            result = try redacted(evidence)
        }
        return MCPTools.content(
            String(decoding: try ServerJSON.encoder.encode(result), as: UTF8.self)
        )
    }

    private func redacted(_ item: some Encodable) throws -> JSONValue {
        let bytes = try ServerJSON.encoder.encode(item)
        return maskText(try JSONDecoder().decode(JSONValue.self, from: bytes))
    }

    private func maskText(_ value: JSONValue) -> JSONValue {
        switch value {
        case .array(let items): return .array(items.map(maskText))
        case .object(let fields):
            var result = fields
            for (key, field) in fields {
                switch (key, field) {
                case ("id", .string), ("sourceID", .string), ("cursor", .string): continue
                default: result[key] = maskText(field)
                }
            }
            return .object(result)
        default: return MCPTools.masked(value)
        }
    }
}
