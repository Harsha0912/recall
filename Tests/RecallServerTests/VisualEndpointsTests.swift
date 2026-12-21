import Foundation
import RecallStorage
import Testing

@testable import RecallServer

private struct EndsRemote: VisualEndpoint {
    let port: UInt16
    let token: String
    var session: String?

    func send(_ data: Data) async throws -> (Data, HTTPURLResponse) {
        let url = try #require(URL(string: "http://127.0.0.1:\(port)/mcp"))
        var request = URLRequest(url: url)
        request.httpMethod = "POST"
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

struct VisualEndpointsTests {
    static let noteKeys: Set<String> = [
        "kind", "request", "continuous", "requested", "images", "boundaries",
    ]

    static func board(
        limits: VisualLimits = VisualFixture.limits,
        displays: [UInt32] = [1]
    ) async throws -> VisualFixture {
        try await VisualFixture.make(
            frames: 5,
            spacing: 1,
            width: 384,
            height: 128,
            displays: displays,
            limits: limits
        )
    }

    func allow(_ fixture: VisualFixture) throws {
        for frame in fixture.frames { try fixture.approve(frame) }
    }

    func span(_ fixture: VisualFixture, _ since: TimeInterval = 0, _ until: TimeInterval = 5)
        -> [String: Any]
    {
        ["since": fixture.at(since), "until": fixture.at(until)]
    }

    func ends(_ fixture: VisualFixture, _ since: TimeInterval = 0, _ until: TimeInterval = 5)
        -> [String: Any]
    {
        var arguments = span(fixture, since, until)
        arguments["endpoints"] = true
        return arguments
    }

    func positions(_ reply: VisualReply) throws -> [Int] {
        try reply.images.map { image in
            let pixels = try #require(RegionPixels(jpeg: image))
            let dark = (0..<5).filter { index in
                pixels.isDark(left: Double(40 + 64 * index), top: 56, side: 16)
            }
            try #require(dark.count == 1)
            return try #require(dark.first)
        }
    }

    func times(_ reply: VisualReply) -> [String] {
        reply.stills.compactMap { $0["capturedAt"] as? String }
    }

    func plain(_ value: JSONValue) throws -> NSDictionary {
        let data = try JSONEncoder().encode(value)
        return try #require(try JSONSerialization.jsonObject(with: data) as? NSDictionary)
    }

    @Test func anImageSessionListsTheOptionAndATextSessionRefusesTheTool() async throws {
        for regions in [false, true] {
            var limits = VisualFixture.limits
            limits.regions = regions
            let fixture = try await Self.board(limits: limits)
            defer { fixture.remove() }
            let server = try fixture.server()
            let names = try await visualToolNames(server)
            #expect(names == MCPTools.names + ["get_screen_image", "check_screen_image_access"])
            let listed = try await visualRPC(server, method: "tools/list").reply["result"]
            let tools = try #require((listed as? [String: Any])?["tools"] as? [NSDictionary])
            let tool = try #require(tools.first { $0["name"] as? String == VisualTool.name })
            #expect(tool == (try plain(VisualTool.definition(regions: regions))))
            let schema = try #require(tool["inputSchema"] as? [String: Any])
            #expect(schema["type"] as? String == "object")
            #expect(schema["additionalProperties"] as? Bool == false)
            #expect(schema["required"] as? [String] == [])
            let properties = try #require(schema["properties"] as? [String: [String: Any]])
            var expected: Set<String> = ["at", "since", "until", "display", "request", "endpoints"]
            if regions { expected.insert("region") }
            #expect(Set(properties.keys) == expected)
            for name in ["at", "since", "until", "request"] {
                #expect(properties[name]?["type"] as? String == "string")
            }
            #expect(properties["display"]?["type"] as? String == "integer")
            #expect(properties["display"]?["minimum"] as? Int == 0)
            #expect(Set(properties["endpoints"]?.keys.map { $0 } ?? []) == ["type", "description"])
            #expect(properties["endpoints"]?["type"] as? String == "boolean")
            let guide = try #require(properties["endpoints"]?["description"] as? String)
            for phrase in [
                "Only with since and until", "first and the last", "false or omitted",
                "do not show what happened between", "Refused with at, region or request",
            ] {
                #expect(guide.contains(phrase), "\(phrase)")
            }
            let hints = try #require(tool["annotations"] as? [String: Bool])
            #expect(hints.values.allSatisfy { !$0 } && hints.count == 4)

            let text = MCPServer(queries: fixture.queries { fixture.opens.add() })
            #expect(try await visualToolNames(text) == MCPTools.names)
            let asked = try await visualRPC(
                text,
                method: "tools/call",
                params: ["name": VisualTool.name, "arguments": ends(fixture)]
            )
            let error = try #require(asked.reply["error"] as? [String: Any])
            #expect(error["code"] as? Int == -32_602)
            #expect(asked.reply["result"] == nil)
            #expect(fixture.opens.value == 0)
            #expect(fixture.user.requests.value.isEmpty)
        }
    }

    @Test func leftOutOrFalseKeepsTheUsualStillsAndTrueSharesOnlyTheFirstAndLast() async throws {
        let fixture = try await Self.board()
        defer {
            fixture.user.gate.update { $0 = nil }
            fixture.remove()
        }
        let ids = fixture.frames.compactMap(\.id)
        try #require(ids.count == 5)
        let server = try fixture.server()

        try allow(fixture)
        let usual = try await screenImage(server, span(fixture))
        #expect(fixture.user.requests.value.last?.candidates == [ids[0], ids[2], ids[4]])
        #expect(try positions(usual) == [0, 2, 4])

        try allow(fixture)
        var off = span(fixture)
        off["endpoints"] = false
        let same = try await screenImage(server, off)
        #expect(fixture.user.requests.value.last?.candidates == [ids[0], ids[2], ids[4]])
        #expect(same.images == usual.images)
        #expect(same.stills as NSArray == usual.stills as NSArray)
        #expect(
            same.note?["requested"] as? [String: String] == usual.note?["requested"]
                as? [String: String]
        )

        try allow(fixture)
        let pair = try await screenImage(server, ends(fixture))
        let pending = try #require(fixture.user.requests.value.last)
        #expect(pending.candidates == [ids[0], ids[4]])
        #expect(pending.region == nil)
        #expect(fixture.gate.status(attempt: pending.attempt) == .delivered)
        #expect(try positions(pair) == [0, 4])
        #expect(pair.images == [usual.images[0], usual.images[2]])
        #expect(pair.stills as NSArray == [usual.stills[0], usual.stills[2]] as NSArray)
        #expect(times(pair) == [fixture.at(0), fixture.at(4)])
        let note = try #require(pair.note)
        #expect(Set(note.keys) == Self.noteKeys)
        #expect(note["kind"] as? String == "screen_stills")
        #expect(note["continuous"] as? Bool == false)
        #expect(note["boundaries"] as? String == VisualTool.boundaries)
        #expect(
            note["requested"] as? [String: String] == usual.note?["requested"] as? [String: String]
        )
        #expect(pair.request == pending.attempt.uuidString)
        #expect(MCPServer.releasedScreenAttempt(in: Data(pair.raw.utf8)) == pending.attempt)
        #expect(Set([usual, same, pair].compactMap(\.request)).count == 3)
        #expect(fixture.user.requests.value.count == 3)
        #expect(fixture.user.submissions.value.count == 3)

        let again = try await screenImage(server, ["request": try #require(pair.request)])
        #expect(again.isUnavailable)
        #expect(again.images.isEmpty)
        #expect(fixture.user.requests.value.count == 3)

        func shifted(_ unproven: [Int], _ expected: [Int]) async throws {
            fixture.origin.surfaces.update { surfaces in
                surfaces = [:]
                for index in unproven { surfaces[ids[index]] = .unproven }
            }
            try allow(fixture)
            let reply = try await screenImage(server, ends(fixture))
            #expect(fixture.user.requests.value.last?.candidates == expected.map { ids[$0] })
            #expect(try positions(reply) == expected)
        }
        try await shifted([0], [1, 4])
        try await shifted([4], [0, 3])
        try await shifted([0, 2, 4], [1, 3])
    }

    @Test func oneEligibleStillIsSharedOnceAndNoStillIsUnavailable() async throws {
        let fixture = try await Self.board()
        defer {
            fixture.user.gate.update { $0 = nil }
            fixture.remove()
        }
        let ids = fixture.frames.compactMap(\.id)
        let server = try fixture.server()

        try allow(fixture)
        let one = try await screenImage(server, ends(fixture, 2, 3))
        #expect(fixture.user.requests.value.last?.candidates == [ids[2]])
        #expect(try positions(one) == [2])
        #expect(one.stills.count == 1)
        #expect(Set(try #require(one.note).keys) == Self.noteKeys)

        try allow(fixture)
        let two = try await screenImage(server, ends(fixture, 1, 3))
        #expect(fixture.user.requests.value.last?.candidates == [ids[1], ids[2]])
        #expect(try positions(two) == [1, 2])

        fixture.origin.surfaces.update { surfaces in
            for index in [0, 1, 3, 4] { surfaces[ids[index]] = .unproven }
        }
        try allow(fixture)
        let lone = try await screenImage(server, ends(fixture))
        #expect(fixture.user.requests.value.last?.candidates == [ids[2]])
        #expect(try positions(lone) == [2])
        fixture.origin.surfaces.update { $0 = [:] }

        let asked = fixture.user.requests.value.count
        try allow(fixture)
        let none = try await screenImage(server, ends(fixture, 2.2, 2.8))
        #expect(none.isUnavailable)
        #expect(none.images.isEmpty)
        #expect(Set(try #require(none.note).keys) == ["kind", "status", "note"])
        #expect(fixture.user.requests.value.count == asked)

        var other = ends(fixture)
        other["display"] = 2
        let elsewhere = try await screenImage(server, other)
        #expect(elsewhere.isUnavailable)
        #expect(fixture.user.requests.value.count == asked)

        #expect(VisualTool.endpoints(of: []) == [])
        #expect(VisualTool.endpoints(of: [4]) == [4])
        #expect(VisualTool.endpoints(of: [4, 9]) == [4, 9])
        #expect(VisualTool.endpoints(of: [4, 9, 11]) == [4, 11])
    }

    @Test func aWrongShapeIsRefusedBeforeAnythingIsLookedUpAndTheCallLimitStillHolds() async throws
    {
        var limits = VisualFixture.limits
        limits.regions = true
        limits.requests = 2
        let fixture = try await Self.board(limits: limits)
        defer {
            fixture.user.gate.update { $0 = nil }
            fixture.remove()
        }
        let server = try fixture.server()
        let since = fixture.at(0)
        let until = fixture.at(5)
        let refused: [[String: Any]] = [
            ["at": fixture.at(2), "endpoints": true],
            ["at": fixture.at(2), "endpoints": false],
            ["at": fixture.at(2), "display": 1, "region": "300,300,300,200", "endpoints": true],
            ["since": since, "until": until, "region": "300,300,300,200", "endpoints": true],
            ["request": UUID().uuidString, "endpoints": true],
            ["since": since, "endpoints": true],
            ["until": until, "endpoints": true],
            ["endpoints": true],
            ["since": since, "until": until, "endpoints": "true"],
            ["since": since, "until": until, "endpoints": 1],
            ["since": since, "until": until, "endpoints": NSNull()],
            ["since": since, "until": until, "endpoints": [true]],
            ["since": since, "until": until, "at": fixture.at(2), "endpoints": true],
        ]
        try allow(fixture)
        for arguments in refused {
            let reply = try await screenImage(server, arguments)
            #expect(reply.isError, "\(arguments)")
            #expect(reply.text == VisualTool.endpointsRules, "\(arguments)")
            #expect(reply.images.isEmpty)
        }
        let typo = try await screenImage(server, ["since": since, "until": until, "ends": true])
        #expect(typo.isError)
        #expect(typo.text.hasPrefix("Unknown parameter ends."))
        let backwards = try await screenImage(
            server,
            ["since": until, "until": since, "endpoints": true]
        )
        #expect(backwards.isError)
        #expect(fixture.user.requests.value.isEmpty)
        #expect(fixture.opens.value == 0)

        for _ in 0..<2 {
            try allow(fixture)
            let reply = try await screenImage(server, ends(fixture))
            #expect(try positions(reply) == [0, 4])
        }
        try allow(fixture)
        let third = try await screenImage(server, ends(fixture))
        #expect(third.isUnavailable)
        #expect(third.images.isEmpty)
        let usual = try await screenImage(server, span(fixture))
        #expect(usual.isUnavailable)
        #expect(fixture.user.requests.value.count == 2)

        let kept: [String: JSONValue] = ["since": .string(since), "until": .string(until)]
        #expect(try VisualTool.endpoints(in: kept).wanted == false)
        #expect(try VisualTool.endpoints(in: kept).rest == kept)
        var wanted = kept
        wanted["endpoints"] = .bool(true)
        #expect(try VisualTool.endpoints(in: wanted).wanted)
        #expect(try VisualTool.endpoints(in: wanted).rest == kept)
        let exact: [String: JSONValue] = ["at": .string(fixture.at(2))]
        #expect(try VisualTool.endpoints(in: exact).rest == exact)
    }

    @Test func aDeclineALockARevokedGrantAndADeletionShareNothing() async throws {
        let fixture = try await Self.board()
        defer {
            fixture.user.gate.update { $0 = nil }
            fixture.remove()
        }
        let ids = fixture.frames.compactMap(\.id)
        let server = try fixture.server()

        try fixture.approve(fixture.frames[0])
        try fixture.approve(fixture.frames[4], as: .decline)
        let declined = try await screenImage(server, ends(fixture))
        #expect(declined.isUnavailable)
        #expect(declined.images.isEmpty)
        let pending = try #require(fixture.user.requests.value.last)
        #expect(pending.candidates == [ids[0], ids[4]])
        let late = try await screenImage(server, ["request": pending.attempt.uuidString])
        #expect(late.isUnavailable)

        try fixture.approve(fixture.frames[0])
        let partial = try await screenImage(server, ends(fixture))
        #expect(partial.images.count <= 1)
        #expect(try positions(partial).allSatisfy { $0 == 0 })
        fixture.user.plans.update { $0 = [:] }

        let asked = fixture.user.requests.value.count
        fixture.locked.update { $0 = true }
        try allow(fixture)
        let locked = try await screenImage(server, ends(fixture))
        #expect(locked.isUnavailable)
        #expect(locked.images.isEmpty)
        fixture.locked.update { $0 = false }

        fixture.trust.access.update { $0 = nil }
        let revoked = try await screenImage(server, ends(fixture))
        #expect(revoked.isUnavailable)
        #expect(revoked.images.isEmpty)
        #expect(fixture.user.requests.value.count == asked)
        fixture.trust.access.update { $0 = .review }

        try allow(fixture)
        let shared = try await screenImage(server, ends(fixture))
        #expect(try positions(shared) == [0, 4])

        _ = try fixture.database.deleteRecords(
            from: fixture.start.addingTimeInterval(-5),
            to: fixture.start.addingTimeInterval(60)
        )
        try allow(fixture)
        let gone = try await screenImage(server, ends(fixture))
        #expect(gone.isUnavailable)
        #expect(gone.images.isEmpty)
    }

    @Test func fullAccessAndARemoteSessionShareTheSameTwoStills() async throws {
        var limits = VisualFixture.limits
        limits.regions = true
        let fixture = try await Self.board(limits: limits)
        defer { fixture.remove() }
        let first = try await fixture.preview(fixture.frames[0]).get()
        let last = try await fixture.preview(fixture.frames[4]).get()

        fixture.trust.access.update { $0 = .full(UUID()) }
        let local = try fixture.server()
        let direct = try await screenImage(local, ends(fixture))
        #expect(direct.images == [first.image, last.image])
        #expect(try positions(direct) == [0, 4])
        #expect(fixture.user.requests.value.isEmpty)
        let request = try #require(direct.request.flatMap(UUID.init(uuidString:)))
        #expect(fixture.gate.status(attempt: request) == .delivered)
        let wide = try await screenImage(local, span(fixture))
        #expect(try positions(wide) == [0, 2, 4])

        let (grant, token) = RemotePairing.create(fullImages: true)
        let remote = RemoteMCP(
            queries: fixture.queries(),
            pairing: grant,
            available: { true },
            origin: fixture.origin,
            imagesAllowed: { true }
        )
        let port = try await remote.start(port: 0)
        defer { remote.stop() }
        let session = try await EndsRemote(port: port, token: token).connected()
        let decoder = JSONDecoder()
        let here = try decoder.decode(
            JSONValue.self,
            from: try await visualRPC(local, method: "tools/list").raw
        )
        let there = try decoder.decode(
            JSONValue.self,
            from: try await visualRPC(session, method: "tools/list").raw
        )
        #expect(here == there)
        let away = try await screenImage(session, ends(fixture))
        #expect(away.images == direct.images)
        #expect(away.stills as NSArray == direct.stills as NSArray)
        #expect(Set(try #require(away.note).keys) == Self.noteKeys)
        #expect(
            away.note?["requested"] as? [String: String] == direct.note?["requested"]
                as? [String: String]
        )
        let usual = try await screenImage(session, span(fixture))
        #expect(usual.images == wide.images)
        let refused = try await screenImage(session, ["at": fixture.at(2), "endpoints": true])
        #expect(refused.isError)
        #expect(refused.text == VisualTool.endpointsRules)
        let once = try await screenImage(session, ["request": try #require(away.request)])
        #expect(once.isUnavailable)
    }
}
