import Foundation
import RecallCore
import RecallKit
import RecallStorage
import Testing

@testable import RecallServer

private struct RemoteClient: VisualEndpoint {
    let port: UInt16
    let token: String
    var session: String?

    func send(_ data: Data, method: String = "POST") async throws -> (Data, HTTPURLResponse) {
        let url = try #require(URL(string: "http://127.0.0.1:\(port)/mcp"))
        var request = URLRequest(url: url)
        request.httpMethod = method
        request.httpBody = data
        request.setValue("Bearer " + token, forHTTPHeaderField: "Authorization")
        request.setValue("application/json", forHTTPHeaderField: "Content-Type")
        request.setValue(session, forHTTPHeaderField: "Mcp-Session-Id")
        let (bytes, response) = try await URLSession.shared.data(for: request)
        return (bytes, try #require(response as? HTTPURLResponse))
    }

    func connected() async throws -> Self {
        let body = Data(
            #"{"jsonrpc":"2.0","id":1,"method":"initialize","params":{"protocolVersion":"2025-06-18"}}"#
                .utf8
        )
        let (_, response) = try await send(body)
        let id = try #require(response.value(forHTTPHeaderField: "Mcp-Session-Id"))
        return Self(port: port, token: token, session: id)
    }

    func handle(_ message: Data) async -> Data? {
        guard let (data, response) = try? await send(message), response.statusCode == 200 else {
            return nil
        }
        return data
    }
}

struct RemoteMCPTests {
    @Test func wireParityAndRevocation() async throws {
        var limits = VisualFixture.limits
        limits.regions = true
        let fixture = try await VisualFixture.make(limits: limits)
        defer { fixture.remove() }
        let (grant, token) = RemotePairing.create(fullImages: false)
        let enabled = VisualLocks(true)
        let handshakes = VisualLocks(0)
        let remote = RemoteMCP(
            queries: fixture.queries(),
            pairing: grant,
            available: { enabled.value },
            origin: fixture.origin,
            initialized: { handshakes.update { $0 += 1 } },
            onEvent: fixture.user.handle
        )
        fixture.user.gate.update { $0 = remote.gate }
        let port = try await remote.start(port: 0)
        defer { remote.stop() }
        let client = RemoteClient(port: port, token: token)
        let wrong = RemoteClient(port: port, token: RemotePairing.create(fullImages: true).1)
        let body = Data(#"{"jsonrpc":"2.0","id":2,"method":"tools/list"}"#.utf8)
        let unauthorized = try await wrong.send(body)
        #expect(unauthorized.1.statusCode == 401)
        #expect(try await visualToolNames(client) == MCPTools.names)
        let session = try await client.connected()
        let notify = Data(#"{"jsonrpc":"2.0","method":"notifications/initialized"}"#.utf8)
        #expect(handshakes.value == 0)
        #expect(try await session.send(notify).1.statusCode == 202)
        #expect(handshakes.value == 1)
        let local = try fixture.server()
        for method in ["tools/list", "resources/list", "resources/templates/list", "prompts/list"] {
            let expected = try await visualRPC(local, method: method).raw
            let actual = try await visualRPC(session, method: method).raw
            let decoder = JSONDecoder()
            let response = try decoder.decode(JSONValue.self, from: actual)
            #expect(try decoder.decode(JSONValue.self, from: expected) == response)
            #expect(response.objectValue?["error"] == nil)
            let result = try #require(response.objectValue?["result"])
            if method == "resources/templates/list" {
                #expect(result == .object(["resourceTemplates": .array([])]))
            }
        }
        let declined = try await screenImage(session, ["at": fixture.at(2)])
        #expect(declined.images.isEmpty)
        try fixture.approve(fixture.frames[1])
        let approved = try await screenImage(session, ["at": fixture.at(2)])
        let preview = try await fixture.preview(fixture.frames[1]).get()
        #expect(approved.images == [preview.image])
        #expect(fixture.user.requests.value.last?.recipient.registration == grant.id)
        enabled.update { $0 = false }
        remote.invalidateSessions()
        #expect(try await session.send(body).1.statusCode == 503)
        enabled.update { $0 = true }
        #expect(try await session.send(body).1.statusCode == 404)
        let previous = try await client.connected()
        let control = RecordingControl(dataDirectory: fixture.folder)
        try control.update { $0.paused = true }
        try control.update { $0.paused = false }
        #expect(try await previous.send(body).1.statusCode == 404)
        let next = try await client.connected()
        #expect(next.session != session.session)
        #expect(try await next.send(Data(), method: "DELETE").1.statusCode == 204)
        #expect(try await next.send(body).1.statusCode == 404)
        remote.revoke()
        #expect(try await client.send(body).1.statusCode == 401)
    }

    @Test func restartAndFullAccess() async throws {
        let fixture = try await VisualFixture.make()
        defer { fixture.remove() }
        let (grant, token) = RemotePairing.create(fullImages: true)
        let saved = try JSONEncoder().encode(grant)
        #expect(!String(decoding: saved, as: UTF8.self).contains(token))
        let restored = try JSONDecoder().decode(RemotePairing.self, from: saved)
        let images = VisualLocks(true)
        let remote = RemoteMCP(
            queries: fixture.queries(),
            pairing: restored,
            available: { true },
            origin: fixture.origin,
            imagesAllowed: { images.value }
        )
        let port = try await remote.start(port: 0)
        defer { remote.stop() }
        let client = RemoteClient(port: port, token: token)
        let session = try await client.connected()
        let result = try await screenImage(session, ["at": fixture.at(2)])
        let preview = try await fixture.preview(fixture.frames[1]).get()
        #expect(result.images == [preview.image])
        images.update { $0 = false }
        remote.invalidateSessions()
        let text = try await client.connected()
        #expect(try await visualToolNames(text) == MCPTools.names)
    }
}

extension RemoteMCPTests {
    @Test func recordedSpeechPaginatesAndSearchesWithLocalMasking() async throws {
        let fixture = try await VisualFixture.make()
        defer { fixture.remove() }
        let start = Date(timeIntervalSince1970: 1_800_000_000)
        for i in 0..<128 {
            let when = start.addingTimeInterval(Double(i))
            try fixture.database.transcripts.insert(
                TranscriptRecord(
                    stream: i.isMultiple(of: 2) ? .mic : .system,
                    startedAt: when,
                    endedAt: when.addingTimeInterval(0.5),
                    speaker: "Jamie",
                    text: "Orchard delivery number \(i) test card 4111 1111 1111 1111"
                )
            )
        }
        let (grant, token) = RemotePairing.create(fullImages: false)
        let remote = RemoteMCP(queries: fixture.queries(), pairing: grant, available: { true })
        let port = try await remote.start(port: 0)
        defer { remote.stop() }
        let client = RemoteClient(port: port, token: token)
        let local = MCPServer(queries: fixture.queries())
        let until = start.addingTimeInterval(129).ISO8601Format()
        func call(_ name: String, _ arguments: [String: Any]) async throws -> String {
            let params: [String: Any] = ["name": name, "arguments": arguments]
            let expected = try await visualRPC(local, method: "tools/call", params: params)
            let actual = try await visualRPC(client, method: "tools/call", params: params)
            let result = try #require(actual.reply["result"] as? [String: Any])
            let content = try #require(result["content"] as? [[String: Any]])
            let value = try #require(content.first?["text"] as? String)
            #expect(!value.contains("4111 1111"))
            let original = try #require(expected.reply["result"] as? [String: Any])
            let blocks = try #require(original["content"] as? [[String: Any]])
            let text = try #require(blocks.first?["text"] as? String)
            let decoder = JSONDecoder()
            #expect(
                try decoder.decode(JSONValue.self, from: Data(value.utf8))
                    == decoder.decode(JSONValue.self, from: Data(text.utf8))
            )
            return value
        }
        var since = start.ISO8601Format()
        var received: [String] = []
        for _ in 0..<12 {
            let value = try await call(
                "get_transcript",
                ["since": since, "until": until, "limit": 13, "speaker": "Jamie"]
            )
            let decoder = JSONDecoder()
            decoder.dateDecodingStrategy = .iso8601
            let page = try decoder.decode(RecordPage.self, from: Data(value.utf8))
            received += page.entries.map(\.text)
            if !page.hasMore { break }
            since = try #require(page.nextSince).ISO8601Format()
        }
        #expect(Set(received).count == 128)
        #expect(received.count == 128)
        #expect(received.allSatisfy { $0.contains("[REDACTED:card]") })
        let search = try await call(
            "search",
            [
                "q": "Orchard", "mode": "keyword", "since": start.ISO8601Format(), "until": until,
                "limit": 80,
            ]
        )
        #expect(search.components(separatedBy: "delivery number").count > 6)
    }

    @Test func ownerHostAndInFlightRevocation() async throws {
        let fixture = try await VisualFixture.make()
        defer { fixture.remove() }
        let (grant, token) = RemotePairing.create(fullImages: false)
        let host = VisualLocks<String?>(nil)
        let remote = RemoteMCP(
            queries: fixture.queries(),
            pairing: grant,
            available: { true },
            publicHost: { host.value }
        )
        defer { remote.stop() }
        var request = HTTPRequest(
            method: "POST",
            path: "/mcp",
            headers: [
                "host": "example.invalid:8443", "content-type": "application/json",
                "authorization": "Bearer " + token,
            ],
            body: Data(#"{"jsonrpc":"2.0","id":1,"method":"tools/list"}"#.utf8)
        )
        #expect(await remote.respond(request).status == 403)
        host.update { $0 = "example.invalid" }
        request.headers["origin"] = "https://example.invalid"
        #expect(await remote.respond(request).status == 403)
        request.headers["origin"] = nil
        let response = await remote.respond(request)
        #expect(response.status == 200)
        let delivery = try #require(response.delivery)
        #expect(delivery.allowed())
        remote.invalidateSessions()
        #expect(!delivery.allowed())
        request.path = "/v1/control"
        #expect(await remote.respond(request).status == 404)
    }
}

extension RemoteMCPTests {
    @Test func approvalBelongsToOneNegotiatedSessionAndCanOnlyBeUsedOnce() async throws {
        let fixture = try await VisualFixture.make()
        defer { fixture.remove() }
        let (grant, token) = RemotePairing.create(fullImages: false)
        let held = VisualLocks(true)
        defer { held.update { $0 = false } }
        fixture.user.before.update {
            $0 = { _ in
                while held.value { try? await Task.sleep(for: .milliseconds(5)) }
            }
        }
        try fixture.approve(fixture.frames[1])
        let remote = RemoteMCP(
            queries: fixture.queries(),
            pairing: grant,
            available: { true },
            origin: fixture.origin,
            approvalWait: .milliseconds(50),
            onEvent: fixture.user.handle
        )
        fixture.user.gate.update { $0 = remote.gate }
        let port = try await remote.start(port: 0)
        defer { remote.stop() }
        let client = RemoteClient(port: port, token: token)
        let asking = try await client.connected()
        let other = try await client.connected()
        let waiting = try await screenImage(asking, ["at": fixture.at(2)])
        #expect(waiting.isAwaiting)
        let request = try #require(waiting.request)
        #expect(try await screenImage(other, ["request": request]).isUnavailable)
        held.update { $0 = false }
        #expect(await fixture.user.eventually { $0.statuses.value.values.contains(.approved) })
        #expect(try await screenImage(other, ["request": request]).isUnavailable)
        #expect(try await screenImage(asking, ["request": request]).images.count == 1)
        #expect(try await screenImage(asking, ["request": request]).isUnavailable)
    }
}

extension RemoteMCPTests {
    @Test func aRemotePairingGetsTheSameTestCardCheckOnlyWithFullImages() async throws {
        let fixture = try await VisualFixture.make(frames: 1)
        defer { fixture.remove() }
        for full in [true, false] {
            let (grant, token) = RemotePairing.create(fullImages: full)
            let images = VisualLocks(true)
            let remote = RemoteMCP(
                queries: fixture.queries(),
                pairing: grant,
                available: { true },
                origin: fixture.origin,
                imagesAllowed: { images.value }
            )
            let port = try await remote.start(port: 0)
            defer { remote.stop() }
            let session = try await RemoteClient(port: port, token: token).connected()
            #expect(try await visualToolNames(session).contains(VisualCheckTool.name))
            let (reply, _) = try await visualRPC(
                session,
                method: "tools/call",
                params: ["name": VisualCheckTool.name, "arguments": [:]]
            )
            let result = try #require(reply["result"] as? [String: Any])
            let blocks = try #require(result["content"] as? [[String: Any]])
            #expect(blocks.count == (full ? 2 : 1))
            #expect(blocks.last?["type"] as? String == (full ? "image" : "text"))
            images.update { $0 = false }
            remote.invalidateSessions()
            let text = try await RemoteClient(port: port, token: token).connected()
            #expect(try await visualToolNames(text) == MCPTools.names)
        }
    }
}
