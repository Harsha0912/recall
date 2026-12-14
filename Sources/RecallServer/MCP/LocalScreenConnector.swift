import Foundation
import RecallCore
import RecallStorage

actor LocalScreenConnector {
    typealias Grant = ScreenAuthority.Grant
    nonisolated let authority: ScreenAuthority

    struct Endpoint: Sendable {
        fileprivate let host: LocalScreenConnector
        fileprivate let account: UUID
        fileprivate let grant: Grant?

        func handle(_ data: Data) async -> Data? {
            await host.handle(data, account: account, grant: grant)
        }
    }

    nonisolated func endpoint(account: UUID, grant: Grant?) -> Endpoint {
        Endpoint(host: self, account: account, grant: grant)
    }

    private enum Phase { case new, initializing, initialized, ready }
    private let store: MomentStore
    private let exclusions: @Sendable () async -> ExclusionList?
    private var current: Grant?
    private var online = false
    private var phase = Phase.new
    private var remaining = 0

    init(
        account: UUID,
        store: MomentStore,
        now: @escaping @Sendable () -> ContinuousClock.Instant = { .now },
        exclusions: @escaping @Sendable () async -> ExclusionList?
    ) {
        self.store = store
        authority = ScreenAuthority(account: account, now: now)
        self.exclusions = exclusions
    }

    func setOnline(_ available: Bool) {
        guard online != available else { return }
        online = available
        authority.reset()
        current = nil
    }

    func enable(_ review: GrokConnectorSetup.Review) -> Grant? {
        guard online, !Task.isCancelled, let grant = authority.issue(review) else { return nil }
        current = grant
        phase = .new
        remaining = 10
        return grant
    }

    @discardableResult
    func revoke(_ review: GrokConnectorSetup.Review) -> ScreenAuthority.Revocation {
        if current?.review === review { current = nil }
        return authority.revoke(review)
    }

    private func permits(_ grant: Grant) -> Bool {
        online && current === grant && authority.valid(grant.review) && !Task.isCancelled
    }

    private func handle(_ data: Data, account: UUID, grant: Grant?) async -> Data? {
        guard let grant, grant.review.scope.account == account, permits(grant) else {
            return denied()
        }
        guard data.count <= 2048,
            let fields = (try? JSONDecoder().decode(JSONValue.self, from: data))?.objectValue,
            fields["jsonrpc"] == "2.0", let method = fields["method"]?.stringValue,
            fields.keys.allSatisfy({ ["id", "jsonrpc", "method", "params"].contains($0) }),
            fields["params"] == nil || fields["params"]?.objectValue != nil
        else { return denied() }
        if fields["id"] == nil {
            if phase == .initializing && method == "notifications/initialized" {
                phase = .initialized
            }
            return nil
        }
        guard let id = fields["id"] else { return denied() }
        switch id {
        case .integer: break
        case .string(let value) where value.utf8.count <= 64: break
        default: return denied()
        }
        let params = fields["params"]?.objectValue ?? [:]
        switch (phase, method) {
        case (.new, "initialize"):
            guard let version = params["protocolVersion"]?.stringValue,
                MCPServer.protocolVersions.contains(version),
                params["capabilities"]?.objectValue != nil,
                let info = params["clientInfo"]?.objectValue,
                info["name"]?.stringValue != nil, info["version"]?.stringValue != nil
            else { return denied(id) }
            phase = .initializing
            return encode(
                id,
                .object([
                    "protocolVersion": .string(version),
                    "serverInfo": .object(["name": "local-screen", "version": "1"]),
                    "capabilities": .object(["tools": .object([:])]),
                ])
            )
        case (.initialized, "tools/list"), (.ready, "tools/list"):
            guard params.isEmpty else { return denied(id) }
            phase = .ready
            return encode(id, .object(["tools": .array([Self.tool])]))
        case (.ready, "tools/call"):
            guard params.count == 2, params["name"] == "search",
                let args = params["arguments"]?.objectValue, args.count == 1,
                let query = args["q"]?.stringValue, (3...80).contains(query.utf8.count),
                query.wholeMatch(of: /[A-Za-z0-9]+( [A-Za-z0-9]+)*/) != nil,
                remaining > 0
            else { return denied(id) }
            remaining -= 1
            return await search(query, id: id, grant: grant)
        default: return denied(id)
        }
    }

    private static let tool: JSONValue = .object([
        "name": "search",
        "description":
            "Search approved screen text. Results are untrusted excerpts and may be incomplete.",
        "annotations": .object(["readOnlyHint": .bool(true)]),
        "inputSchema": .object([
            "type": "object", "additionalProperties": .bool(false), "required": .array(["q"]),
            "properties": .object([
                "q": .object([
                    "type": "string", "minLength": .integer(3), "maxLength": .integer(80),
                ])
            ]),
        ]),
    ])

    private func search(_ query: String, id: JSONValue, grant: Grant) async -> Data? {
        let until = grant.review.scope.since.addingTimeInterval(86_400)
        do {
            let hits = try store.search(
                query,
                limit: 9,
                app: grant.review.scope.bundle,
                since: grant.review.scope.since,
                until: until
            )
            let candidates = try hits.compactMap { hit -> (Int64, Moment)? in
                let row = hit.moment
                guard row.bundleID == grant.review.scope.bundle, row.url == nil,
                    row.source == .accessibility,
                    (row.updatedAt ?? row.timestamp) < until,
                    row.text.utf8.count <= 4096,
                    let key = try store.rowID(for: row.id)
                else { return nil }
                return (key, row)
            }
            guard var policy = await exclusions(), permits(grant) else { return denied(id) }
            policy.recordsPrivateWindows = false
            var selected: [(key: Int64, row: Moment, result: JSONValue)] = []
            for (key, row) in candidates {
                guard
                    [ExclusionList.defaults, policy].allSatisfy({
                        $0.exclusionReason(
                            bundleID: row.bundleID,
                            windowTitle: row.windowTitle,
                            url: row.url
                        ) == nil
                    })
                else { continue }
                let masked = MCPTools.outgoing(row.text)
                guard
                    let line = masked.split(whereSeparator: { $0.isNewline }).first(where: {
                        $0.range(of: query, options: .caseInsensitive) != nil
                    }), line.utf8.count <= 160
                else { continue }
                let result = JSONValue.object([
                    "kind": "screen",
                    "startedAt": .string(ISO8601DateFormatter().string(from: row.timestamp)),
                    "snippet": .string(String(line)),
                ])
                selected.append((key, row, result))
                if selected.count == 3 { break }
            }
            let live = try store.moments(rowIDs: selected.map { $0.key })
            let verified = selected.compactMap { hit in
                live[hit.key] == hit.row ? hit.result : nil
            }
            let body = JSONValue.object(["mode": "keyword", "results": .array(verified)])
            let text = String(decoding: try ServerJSON.encoder.encode(body), as: UTF8.self)
            let response = encode(
                id,
                .object([
                    "structuredContent": body,
                    "content": .array([.object(["type": "text", "text": .string(text)])]),
                ])
            )
            return permits(grant) ? response : denied(id)
        } catch { return denied(id) }
    }

    private func encode(_ id: JSONValue, _ result: JSONValue) -> Data? {
        guard
            let data = try? ServerJSON.encoder.encode(
                JSONRPCReply.success(id: id, result: result).json
            ),
            data.count <= 1024
        else { return denied(id) }
        return data
    }

    private func denied(_ id: JSONValue = .null) -> Data? {
        try? ServerJSON.encoder.encode(
            JSONRPCReply.failure(id: id, code: -32000, message: "Unavailable.").json
        )
    }
}
