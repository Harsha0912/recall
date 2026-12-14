import Foundation
import RecallCore
import RecallStorage

@MainActor
protocol RetainedSearchChannel: AnyObject {
    func waitForCapacity() async -> Bool
    func send(_ data: Data)
}

@MainActor
final class RetainedSearchDelivery {
    private let consent: RemoteSearchConsent
    private let search: RetainedSearch
    private let currentPolicy: @MainActor () -> ExclusionList?
    private var local: RetainedSearch.Approval?

    init(
        consent: RemoteSearchConsent,
        database: RecallDatabase,
        peer: RetainedSearch.Peer,
        policy: @escaping @Sendable () async -> ExclusionList?,
        currentPolicy: @escaping @MainActor () -> ExclusionList?,
        verifiedOrigins: @escaping @Sendable () -> [RetainedSearch.Origin]
    ) {
        self.consent = consent
        self.currentPolicy = currentPolicy
        search = RetainedSearch(
            database: database,
            peer: peer,
            policy: policy,
            verifiedOrigins: verifiedOrigins
        )
    }

    private func authorized(_ peer: RetainedSearch.Peer) -> Bool {
        (try? consent.requireLocalPeer(account: peer.account, client: peer.client)) != nil
    }

    func reviewLocally(_ scope: RetainedSearch.Scope) async -> RetainedSearch.Review? {
        guard authorized(scope.peer) else { return nil }
        local = nil
        await search.setOnline(true)
        guard let review = await search.review(scope), authorized(scope.peer) else { return nil }
        return review
    }

    func acceptLocally(_ review: RetainedSearch.Review) async -> Bool {
        guard authorized(review.scope.peer),
            let approval = await search.approve(review),
            authorized(review.scope.peer)
        else { return false }
        local = approval
        return true
    }

    func disconnect() async {
        local = nil
        await search.setOnline(false)
    }

    func deliver(
        _ data: Data,
        for scope: RetainedSearch.Scope,
        on channel: any RetainedSearchChannel
    ) async {
        guard data.count <= 2048,
            let fields = (try? JSONDecoder().decode(JSONValue.self, from: data))?.objectValue,
            fields.count == 4, fields["jsonrpc"] == "2.0", fields["method"] == "tools/call",
            let id = fields["id"], let params = fields["params"]?.objectValue,
            let query = GrokSearchParameters.query(params)
        else { return }
        switch id {
        case .integer: break
        case .string(let value) where (1...64).contains(value.utf8.count): break
        default: return
        }
        let channelID = ObjectIdentifier(channel)
        guard let approved = local, approved.scope == scope,
            let caller = try? consent.verifiedCaller(for: channelID),
            caller.account == scope.peer.account, caller.client == scope.peer.client,
            let batch = await search.prepare(query, scope: scope, approval: approved),
            local === approved, (try? consent.verifiedCaller(for: channelID)) == caller,
            let encoded = try? response(id: id, batch: batch, source: scope.source),
            encoded.count <= 2048,
            await channel.waitForCapacity(),
            await search.valid(approved), local === approved,
            let policy = currentPolicy(),
            (try? consent.verifiedCaller(for: channelID)) == caller, !Task.isCancelled
        else { return }
        batch.enqueueIfCurrent(policy) {
            guard (try? consent.verifiedCaller(for: channelID)) == caller,
                currentPolicy() == policy, consent.proofIsCurrent(for: caller),
                local === approved, approved.isFresh, !Task.isCancelled
            else { return }
            channel.send(encoded)
        }
    }

    private func response(
        id: JSONValue,
        batch: RetainedSearch.Prepared,
        source: RetainedSearch.Source
    ) throws -> Data {
        let kind: String =
            switch source {
            case .screen: "screen"
            case .speech(let stream): stream.rawValue
            }
        let results = batch.hits.map { hit in
            JSONValue.object([
                "kind": .string(kind),
                "startedAt": .string(hit.startedAt.ISO8601Format()),
                "snippet": .string(hit.snippet),
            ])
        }
        let body = JSONValue.object([
            "exhaustive": .bool(false), "coverage": .string(batch.coverage),
            "results": .array(results),
        ])
        let text = String(decoding: try ServerJSON.encoder.encode(body), as: UTF8.self)
        let result = JSONValue.object([
            "structuredContent": body,
            "content": .array([.object(["type": "text", "text": .string(text)])]),
        ])
        return try ServerJSON.encoder.encode(JSONRPCReply.success(id: id, result: result).json)
    }
}
