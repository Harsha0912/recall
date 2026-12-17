import Foundation
import RecallCore
import RecallKit
import RecallStorage
import Testing

@testable import RecallServer

struct MCPVisualTests {
    @Test func withoutInjectedSharingTheServerKeepsNineToolsAndRefusesScreenImages() async throws {
        let fixture = try await VisualFixture.make()
        defer { fixture.remove() }
        try await fixture.approve(fixture.frames[1])
        let plain = MCPServer(queries: fixture.queries { fixture.opens.add() })

        let names = try await visualToolNames(plain)
        #expect(names == MCPTools.names)
        #expect(names.count == 9)
        let asked = try await visualRPC(
            plain,
            method: "tools/call",
            params: [
                "name": VisualTool.name,
                "arguments": [
                    "at": fixture.at(2), "approved": true,
                    "registration": fixture.registration.uuidString,
                ],
            ]
        )
        let error = try #require(asked.reply["error"] as? [String: Any])
        let listed = MCPTools.names.joined(separator: ", ")
        #expect(error["code"] as? Int == -32_602)
        #expect(
            error["message"] as? String == "Unknown tool \"get_screen_image\". Tools: \(listed)."
        )
        #expect(asked.reply["result"] == nil)
        #expect(fixture.opens.value == 0)
        #expect(fixture.ledger.readCount == 0)
        #expect(fixture.ledger.waiting.count == 1)

        let enabled = fixture.server()
        #expect(try await visualToolNames(enabled) == MCPTools.names + [VisualTool.name])
        let before = try await visualRPC(plain, method: "tools/list").reply["result"]
        let after = try await visualRPC(enabled, method: "tools/list").reply["result"]
        let plainTools = try #require((before as? [String: Any])?["tools"] as? [NSDictionary])
        let enabledTools = try #require((after as? [String: Any])?["tools"] as? [NSDictionary])
        #expect(Array(enabledTools.prefix(9)) == plainTools)
        let hints = try #require(enabledTools.last?["annotations"] as? [String: Bool])
        #expect(
            hints == [
                "readOnlyHint": false, "destructiveHint": false, "idempotentHint": false,
                "openWorldHint": false,
            ]
        )
        let schema = try #require(enabledTools.last?["inputSchema"] as? [String: Any])
        #expect(schema["additionalProperties"] as? Bool == false)
        #expect(
            Set((schema["properties"] as? [String: Any] ?? [:]).keys)
                == ["at", "since", "until", "display"]
        )
        let started = #"{"jsonrpc":"2.0","id":7,"method":"initialize","params":{}}"#
        let plainStart = try #require(await plain.handle(Data(started.utf8)))
        let enabledStart = try #require(await enabled.handle(Data(started.utf8)))
        #expect(plainStart == enabledStart)
    }

    @Test func theLocalHTTPServerKeepsNineToolsAndRefusesScreenImages() async throws {
        let test = try await TestServer.start()
        defer { test.stop() }
        func post(_ message: String) async throws -> [String: Any] {
            let reply = try await test.fetch(
                "/mcp",
                method: "POST",
                token: test.token,
                body: Data(message.utf8)
            )
            return try #require(
                try JSONSerialization.jsonObject(with: reply.body) as? [String: Any]
            )
        }

        let list = try await post(#"{"jsonrpc":"2.0","id":1,"method":"tools/list"}"#)
        let tools = try #require((list["result"] as? [String: Any])?["tools"] as? [[String: Any]])
        #expect(tools.compactMap { $0["name"] as? String } == MCPTools.names)
        let call = try await post(
            #"{"jsonrpc":"2.0","id":2,"method":"tools/call","params":{"name":"get_screen_image","#
                + #""arguments":{"at":"2026-11-28T14:30:00Z"}}}"#
        )
        #expect((call["error"] as? [String: Any])?["code"] as? Int == -32_602)
        #expect(call["result"] == nil)
    }

    @Test func anApprovedStillArrivesOnceAsOneImageBlock() async throws {
        let fixture = try await VisualFixture.make(client: .claudeDesktop)
        defer { fixture.remove() }
        let frame = fixture.frames[1]
        let approval = try await fixture.approve(frame)
        let server = fixture.server()

        let reply = try await screenImage(server, ["at": fixture.at(2)])

        #expect(!reply.isError)
        #expect(reply.blocks.count == 2)
        let image = try #require(reply.images.first)
        #expect(visualDigest(image) == approval.sha256)
        let size = try #require(visualPixelSize(image))
        let note = try #require(reply.note)
        let keys: Set = ["kind", "continuous", "requested", "images", "hasMore", "boundaries"]
        #expect(Set(note.keys) == keys)
        #expect(note["kind"] as? String == "screen_stills")
        #expect(note["continuous"] as? Bool == false)
        #expect(note["hasMore"] as? Bool == false)
        #expect(note["boundaries"] as? String == VisualTool.boundaries)
        #expect((note["requested"] as? [String: String]) == ["at": fixture.at(2)])
        let still = try #require(reply.stills.first)
        #expect(reply.stills.count == 1)
        #expect(
            Set(still.keys) == [
                "capturedAt", "offsetMs", "display", "app", "mimeType", "width", "height", "speech",
            ]
        )
        #expect(still["capturedAt"] as? String == fixture.at(2))
        #expect(still["offsetMs"] as? Int == 0)
        #expect(still["display"] as? Int == 1)
        #expect(still["app"] as? String == "Sketch")
        #expect(still["mimeType"] as? String == "image/jpeg")
        #expect(still["width"] as? Int == size.width)
        #expect(still["height"] as? Int == size.height)
        #expect(max(size.width, size.height) <= 768)
        #expect(still["speech"] is NSNull)
        #expect(fixture.ledger.waiting.isEmpty)
        #expect(!fixture.hasPlaintextMedia)
        for leak in [fixture.folder.path, "media/", ".enc", "recall-visual", approval.sha256] {
            #expect(!reply.raw.contains(leak))
        }

        let again = try await screenImage(server, ["at": fixture.at(2)])
        #expect(again.isUnavailable)
        #expect(again.blocks.count == 1)
    }

    @Test func rendersOfOneFrameRepeatExactly() async throws {
        let fixture = try await VisualFixture.make()
        defer { fixture.remove() }
        let id = try #require(fixture.frames[2].id)

        var digests: Set<String> = []
        for _ in 0..<4 {
            digests.insert(try await fixture.queries().visualPreview(frameID: id).get().sha256)
        }

        #expect(digests.count == 1)
        #expect(!fixture.hasPlaintextMedia)
    }

    @Test func anApprovalForAnotherRecipientStoreUserOrTimeSharesNothing() async throws {
        let fixture = try await VisualFixture.make()
        defer { fixture.remove() }
        let frame = fixture.frames[1]
        let now = Date()
        let elsewhere = fixture.otherClient.rawValue
        let changes: [(inout VisualApproval) -> Void] = [
            { $0.recipient.registration = UUID() },
            { $0.recipient.client = elsewhere },
            { $0.recipient.client = "" },
            { $0.store = "0000000000000000" },
            { $0.user += 1 },
            {
                $0.approvedAt = now.addingTimeInterval(-700)
                $0.expiresAt = now.addingTimeInterval(-100)
            },
            { $0.expiresAt = now.addingTimeInterval(3_600) },
            {
                $0.approvedAt = now.addingTimeInterval(60)
                $0.expiresAt = now.addingTimeInterval(120)
            },
            {
                $0.approvedAt = frame.capturedAt.addingTimeInterval(-1)
                $0.expiresAt = frame.capturedAt.addingTimeInterval(599)
            },
        ]
        let server = fixture.server()
        let none = try await screenImage(server, ["at": fixture.at(2)])
        #expect(none.isUnavailable)
        #expect(none.bytes < 400)
        for change in changes {
            let approval = try await fixture.approve(frame, change: change)
            let reply = try await screenImage(server, ["at": fixture.at(2)])
            #expect(reply.isUnavailable)
            #expect(reply.raw == none.raw)
            #expect(fixture.ledger.waiting == [approval])
            fixture.ledger.revoke(approval.id)
        }
        #expect(fixture.opens.value == 0)

        try await fixture.approve(frame)
        let consent = try await screenImage(server, ["at": fixture.at(2), "approved": true])
        #expect(consent.isError)
        #expect(consent.images.isEmpty)
        #expect(consent.text.contains("Unknown parameter approved"))
        let claimed = try await screenImage(
            server,
            ["at": fixture.at(2), "registration": fixture.registration.uuidString]
        )
        #expect(claimed.isError)
        #expect(claimed.images.isEmpty)
        #expect(fixture.ledger.waiting.count == 1)
        let other = try await screenImage(
            fixture.server(registration: UUID()),
            ["at": fixture.at(2)]
        )
        #expect(other.isUnavailable)
        let late = try await screenImage(
            fixture.server(now: { Date().addingTimeInterval(VisualApproval.longestLifetime + 1) }),
            ["at": fixture.at(2)]
        )
        #expect(late.isUnavailable)
        #expect(fixture.opens.value == 0)
        #expect(fixture.ledger.waiting.count == 1)
        #expect(try await screenImage(server, ["at": fixture.at(2)]).images.count == 1)
    }

    @Test func aStillIsNeverALaterFrameANearestFrameOrASupersededOne() async throws {
        let fixture = try await VisualFixture.make()
        defer { fixture.remove() }
        let server = fixture.server()

        try await fixture.approve(fixture.frames[1])
        let shortly = try await screenImage(server, ["at": fixture.at(2.5)])
        #expect(shortly.stills.first?["capturedAt"] as? String == fixture.at(2))
        #expect(shortly.stills.first?["offsetMs"] as? Int == -500)
        #expect(shortly.images.count == 1)

        let waiting = try await fixture.approve(fixture.frames[1])
        #expect(try await screenImage(server, ["at": fixture.at(1.9)]).isUnavailable)
        #expect(try await screenImage(server, ["at": fixture.at(120)]).isUnavailable)
        let ahead = VisualTool.stamp(Date().addingTimeInterval(60))
        #expect(try await screenImage(server, ["at": ahead]).isUnavailable)
        #expect(fixture.ledger.waiting == [waiting])
        #expect(try await screenImage(server, ["at": fixture.at(4.5)]).isUnavailable)
        #expect(fixture.ledger.waiting.isEmpty)
        #expect(fixture.opens.value == 1)

        try await fixture.approve(fixture.frames[3])
        let held = try await screenImage(server, ["at": fixture.at(7.9)])
        #expect(held.stills.first?["capturedAt"] as? String == fixture.at(6))
        #expect(held.stills.first?["offsetMs"] as? Int == -1_900)
        try await fixture.approve(fixture.frames[3])
        #expect(try await screenImage(server, ["at": fixture.at(8)]).isUnavailable)
        #expect(fixture.ledger.waiting.isEmpty)
    }

    @Test func aStillStandsForAtMostFiveSecondsWhileItsWindowIsStillSeen() async throws {
        let long = try await VisualFixture.make(frames: 2, spacing: 6)
        defer { long.remove() }
        let server = long.server()
        let old = try await long.approve(long.frames[0])
        #expect(try await screenImage(server, ["at": long.at(5.5)]).isUnavailable)
        #expect(long.ledger.waiting == [old])
        let limit = try await screenImage(server, ["at": long.at(5)])
        #expect(limit.stills.first?["offsetMs"] as? Int == -5_000)
        #expect(limit.stills.first?["capturedAt"] as? String == long.at(0))

        let brief = try await VisualFixture.make(frames: 2, spacing: 6) { start in
            [
                VisualFixture.moment(
                    at: start.addingTimeInterval(-1),
                    until: start.addingTimeInterval(1.5)
                )
            ]
        }
        defer { brief.remove() }
        try await brief.approve(brief.frames[0])
        #expect(try await screenImage(brief.server(), ["at": brief.at(3)]).images.count == 1)
        try await brief.approve(brief.frames[0])
        #expect(try await screenImage(brief.server(), ["at": brief.at(4)]).isUnavailable)
        #expect(brief.ledger.waiting.isEmpty)
    }

    @Test func aStillCanBeAskedForAtItsOwnReportedTime() async throws {
        let fixture = try await VisualFixture.make(offset: 0.0014)
        defer { fixture.remove() }
        let server = fixture.server()
        let frame = fixture.frames[1]
        let reported = VisualTool.stamp(frame.capturedAt)
        #expect(reported.hasSuffix(".001Z"))
        #expect(try #require(VisualTool.exactTime(reported)) < frame.capturedAt)

        try await fixture.approve(frame)
        let whole = try await screenImage(server, ["since": fixture.at(1), "until": fixture.at(3)])
        #expect(whole.stills.first?["capturedAt"] as? String == reported)
        #expect(whole.stills.first?["offsetMs"] as? Int == 1_000)
        try await fixture.approve(frame)
        let exact = try await screenImage(server, ["at": reported])
        #expect(exact.images.count == 1)
        #expect(exact.stills.first?["capturedAt"] as? String == reported)
        #expect(exact.stills.first?["offsetMs"] as? Int == 0)
        #expect((exact.note?["requested"] as? [String: String]) == ["at": reported])
    }

    @Test func onlyExactUTCTimesAndKnownArgumentsAreAccepted() async throws {
        let fixture = try await VisualFixture.make()
        defer { fixture.remove() }
        let approval = try await fixture.approve(fixture.frames[1])
        let server = fixture.server()
        let day = fixture.at(2).prefix(10)

        for loose in [
            "2h", "14:05", "today", String(day), "5 minutes ago", "\(day)T10:00:00+05:30",
            "\(day)T10:00:00", "\(day)t10:00:00z", "\(day)T10:00:00Z tomorrow",
            "\(day)T10:00:00.1234Z", "\(day)T10:00:00.\u{665}Z", "\(day)T10:00:0\u{665}Z",
            "\(day) 10:00:00Z",
        ] {
            let reply = try await screenImage(server, ["at": loose])
            #expect(reply.isError, "\(loose)")
            #expect(reply.text.contains("exact UTC time"), "\(loose)")
            #expect(reply.images.isEmpty)
        }
        let mixed: [[String: Any]] = [
            [:], ["at": fixture.at(2), "since": fixture.at(0)], ["since": fixture.at(0)],
            ["until": fixture.at(4)], ["at": fixture.at(2), "display": "left"],
            ["at": fixture.at(2), "display": -1], ["at": 2], ["at": ["x"]],
            ["at": fixture.at(2), "limit": 3],
        ]
        for arguments in mixed {
            let reply = try await screenImage(server, arguments)
            #expect(reply.isError, "\(arguments)")
            #expect(reply.images.isEmpty)
        }
        #expect(fixture.ledger.waiting == [approval])
        #expect(fixture.opens.value == 0)

        #expect(try await screenImage(server, ["at": fixture.at(2), "display": 2]).isUnavailable)
        #expect(fixture.ledger.waiting == [approval])
        let shown = try await screenImage(server, ["at": fixture.at(2), "display": 1])
        #expect(shown.images.count == 1)
    }

    @Test func aShortIntervalReturnsOrderedApprovedStillsOnce() async throws {
        let fixture = try await VisualFixture.make()
        defer { fixture.remove() }
        let server = fixture.server()
        for frame in fixture.frames {
            try await fixture.approve(frame)
        }
        let span = ["since": fixture.at(0), "until": fixture.at(7)]

        let first = try await screenImage(server, span)
        #expect(first.images.count == 3)
        #expect(Set(first.images).count == 3)
        #expect(
            first.stills.compactMap { $0["capturedAt"] as? String }
                == [fixture.at(0), fixture.at(2), fixture.at(4)]
        )
        #expect(first.stills.compactMap { $0["offsetMs"] as? Int } == [0, 2_000, 4_000])
        #expect(first.note?["hasMore"] as? Bool == true)
        #expect(first.note?["continuous"] as? Bool == false)
        #expect((first.note?["requested"] as? [String: String]) == span)

        let second = try await screenImage(server, span)
        #expect(second.stills.compactMap { $0["offsetMs"] as? Int } == [6_000])
        #expect(second.images.count == 1)
        #expect(second.note?["hasMore"] as? Bool == false)
        #expect(try await screenImage(server, span).isUnavailable)

        try await fixture.approve(fixture.frames[0])
        try await fixture.approve(fixture.frames[1])
        let edge = try await screenImage(server, ["since": fixture.at(0), "until": fixture.at(2)])
        #expect(edge.stills.compactMap { $0["capturedAt"] as? String } == [fixture.at(0)])
        #expect(edge.note?["hasMore"] as? Bool == false)
        let instant = try await screenImage(
            server,
            ["since": fixture.at(2), "until": fixture.at(2.001)]
        )
        #expect(instant.stills.compactMap { $0["capturedAt"] as? String } == [fixture.at(2)])
        #expect(instant.stills.compactMap { $0["offsetMs"] as? Int } == [0])
        #expect(fixture.ledger.waiting.isEmpty)

        for wide in [
            ["since": fixture.at(0), "until": fixture.at(61)],
            ["since": fixture.at(2), "until": fixture.at(2)],
            ["since": fixture.at(4), "until": fixture.at(2)],
        ] {
            let reply = try await screenImage(server, wide)
            #expect(reply.isError)
            #expect(reply.images.isEmpty)
        }
    }

    @Test func oneDeadApprovalDoesNotWithholdTheOtherStills() async throws {
        let fixture = try await VisualFixture.make()
        defer { fixture.remove() }
        let server = fixture.server()
        let low = try #require(UUID(uuidString: "00000000-0000-4000-8000-000000000001"))
        try await fixture.approve(fixture.frames[0])
        try await fixture.approve(fixture.frames[1]) {
            $0.id = low
            $0.sha256 = String($0.sha256.reversed())
        }
        try await fixture.approve(fixture.frames[1])
        try await fixture.approve(fixture.frames[2])
        try await fixture.approve(fixture.frames[3])
        try fixture.database.video.deleteFrames(
            from: fixture.start,
            to: fixture.start.addingTimeInterval(1)
        )
        let span = ["since": fixture.at(0), "until": fixture.at(7)]

        let first = try await screenImage(server, span)
        #expect(first.stills.compactMap { $0["offsetMs"] as? Int } == [4_000])
        #expect(first.note?["hasMore"] as? Bool == true)
        let second = try await screenImage(server, span)
        #expect(second.stills.compactMap { $0["offsetMs"] as? Int } == [2_000, 6_000])
        #expect(second.note?["hasMore"] as? Bool == false)
        #expect(fixture.ledger.waiting.isEmpty)
        #expect(try await screenImage(server, span).isUnavailable)
    }

    @Test func sharingRulesChangedAfterApprovalWithholdTheStill() async throws {
        let fixture = try await VisualFixture.make(client: .claudeDesktop)
        defer { fixture.remove() }
        let server = fixture.server()
        let later = fixture.start.addingTimeInterval(7).timeIntervalSinceReferenceDate
        let span = #"{"bundleID":"example.sketch","start":\#(later),"end":\#(later + 1)}"#
        let rules = [
            #"{"claudeHiddenBundleIDs":["example.sketch"]}"#,
            #"{"claudeHiddenHosts":["example.com"]}"#,
            #"{"aiHiddenIntervals":[\#(span)]}"#,
            #"{"excludedBundleIDs":["example.sketch"]}"#,
            #"{"excludedHosts":["draw.example.com"]}"#,
            #"{"visualRecord":{"enabled":false}}"#,
        ]

        for rule in rules {
            try fixture.configure("{}")
            try await fixture.approve(fixture.frames[1])
            try fixture.configure(rule)
            let reply = try await screenImage(server, ["at": fixture.at(2)])
            #expect(reply.isUnavailable, "\(rule)")
            #expect(fixture.ledger.waiting.isEmpty, "\(rule)")
        }
        #expect(fixture.opens.value == 0)

        try fixture.configure("{}")
        let approval = try await fixture.approve(fixture.frames[1])
        try fixture.configure(rules[0])
        _ = try await visualRPC(server, method: "tools/list")
        try FileManager.default.removeItem(
            at: fixture.folder.appendingPathComponent(UserSettings.fileName)
        )
        #expect(try await screenImage(server, ["at": fixture.at(2)]).isUnavailable)

        try fixture.configure("{}")
        try await fixture.approve(fixture.frames[1])
        try fixture.configure("{not json")
        let broken = try await visualRPC(
            server,
            method: "tools/call",
            params: ["name": VisualTool.name, "arguments": ["at": fixture.at(2)]]
        )
        #expect(broken.reply["result"] == nil)
        #expect((broken.reply["error"] as? [String: Any])?["code"] as? Int == -32_603)
        #expect(fixture.ledger.waiting.count == 1)
        #expect(fixture.ledger.waiting.first != approval)
        #expect(fixture.opens.value == 0)

        try fixture.configure("{}")
        #expect(try await screenImage(server, ["at": fixture.at(2)]).images.count == 1)
    }

    @Test func deletedOrAwayRecordingsWithholdApprovedStills() async throws {
        let fixture = try await VisualFixture.make()
        defer { fixture.remove() }
        for frame in fixture.frames {
            try await fixture.approve(frame)
        }
        let server = fixture.server()

        try fixture.database.video.deleteFrames(
            from: fixture.start,
            to: fixture.start.addingTimeInterval(1)
        )
        #expect(try await screenImage(server, ["at": fixture.at(0)]).isUnavailable)
        try fixture.database.moments.recordAway(
            from: fixture.start.addingTimeInterval(1.5),
            to: fixture.start.addingTimeInterval(2.5)
        )
        #expect(try await screenImage(server, ["at": fixture.at(2)]).isUnavailable)
        #expect(fixture.opens.value == 0)
        #expect(try await screenImage(server, ["at": fixture.at(6)]).images.count == 1)
        try fixture.database.video.deleteSegments(
            from: fixture.start,
            to: fixture.start.addingTimeInterval(10)
        )
        #expect(try await screenImage(server, ["at": fixture.at(4)]).isUnavailable)
        #expect(fixture.ledger.waiting.isEmpty)
        #expect(!fixture.hasPlaintextMedia)
    }

    @Test func aMissingMediaFileWithholdsTheStill() async throws {
        let fixture = try await VisualFixture.make()
        defer { fixture.remove() }
        try await fixture.approve(fixture.frames[1])
        try FileManager.default.removeItem(at: fixture.folder.appendingPathComponent("media"))

        let reply = try await screenImage(fixture.server(), ["at": fixture.at(2)])

        #expect(reply.isUnavailable)
        #expect(fixture.ledger.waiting.isEmpty)
    }

    @Test func changesWhileDecodingWithholdThePixels() async throws {
        let fixture = try await VisualFixture.make()
        defer { fixture.remove() }
        let folder = fixture.folder
        let ledger = fixture.ledger
        let database = fixture.database
        let start = fixture.start
        try fixture.configure("{}")

        func decoded(at second: TimeInterval = 2, _ work: @escaping @Sendable () -> Void)
            async throws -> VisualReply
        {
            let opened = fixture.opens.value
            let reply = try await screenImage(
                fixture.server(whileDecoding: work),
                ["at": fixture.at(second)]
            )
            #expect(fixture.opens.value == opened + 1)
            return reply
        }

        let revoked = try await fixture.approve(fixture.frames[1])
        #expect(try await decoded { ledger.revoke(revoked.id) }.isUnavailable)

        let taken = try await fixture.approve(fixture.frames[1])
        #expect(try await decoded { _ = try? ledger.redeem([taken], at: Date()) }.isUnavailable)

        for rule in [
            #"{"claudeHiddenBundleIDs":["example.sketch"]}"#,
            #"{"excludedBundleIDs":["example.sketch"]}"#,
        ] {
            try await fixture.approve(fixture.frames[1])
            #expect(
                try await decoded { _ = try? VisualFixture.configure(rule, in: folder) }
                    .isUnavailable
            )
            #expect(fixture.ledger.waiting.isEmpty)
            try fixture.configure("{}")
        }

        try await fixture.approve(fixture.frames[1])
        #expect(try await decoded {}.images.count == 1)

        let refused = try await fixture.approve(fixture.frames[1])
        ledger.refuseRedeem(true)
        #expect(try await decoded {}.isUnavailable)
        #expect(fixture.ledger.waiting == [refused])
        ledger.refuseRedeem(false)
        #expect(try await decoded {}.images.count == 1)

        let previewed = try #require(fixture.frames[1].id)
        let hide = #"{"claudeHiddenBundleIDs":["example.sketch"]}"#
        let preview = await fixture.queries {
            _ = try? VisualFixture.configure(hide, in: folder)
        }.visualPreview(frameID: previewed)
        #expect(preview == .failure(.hidden))
        try fixture.configure("{}")

        let expiring = try await fixture.approve(fixture.frames[1])
        let opens = fixture.opens
        let before = opens.value
        let expired = try await screenImage(
            fixture.server(now: {
                opens.value > before
                    ? expiring.expiresAt.addingTimeInterval(1) : Date()
            }),
            ["at": fixture.at(2)]
        )
        #expect(expired.isUnavailable)
        #expect(opens.value == before + 1)
        #expect(fixture.ledger.waiting == [expiring])
        fixture.ledger.revoke(expiring.id)

        try await fixture.approve(fixture.frames[3])
        #expect(
            try await decoded(at: 6) {
                _ = try? database.video.deleteFrames(
                    from: start.addingTimeInterval(5),
                    to: start.addingTimeInterval(7)
                )
            }.isUnavailable
        )

        try await fixture.approve(fixture.frames[1])
        #expect(
            try await decoded {
                _ = try? database.moments.recordAway(
                    from: start.addingTimeInterval(1.5),
                    to: start.addingTimeInterval(2.5)
                )
            }.isUnavailable
        )
        #expect(fixture.ledger.waiting.isEmpty)
        #expect(!fixture.hasPlaintextMedia)
    }

    @Test func oneApprovalSharesOneImageAcrossConcurrentCalls() async throws {
        let fixture = try await VisualFixture.make()
        defer { fixture.remove() }
        try await fixture.approve(fixture.frames[1])
        let server = fixture.server()
        let at = fixture.at(2)

        let shared = await withTaskGroup(of: Int.self) { group in
            for _ in 0..<8 {
                group.addTask { (try? await screenImage(server, ["at": at]).images.count) ?? -1 }
            }
            var counts: [Int] = []
            for await count in group { counts.append(count) }
            return counts
        }

        #expect(shared.sorted() == [0, 0, 0, 0, 0, 0, 0, 1])
        #expect(fixture.ledger.waiting.isEmpty)
    }

    @Test func anApprovalIsBoundToItsFrameTimeDisplayAndContent() async throws {
        let fixture = try await VisualFixture.make()
        defer { fixture.remove() }
        let frame = fixture.frames[1]
        let other = try #require(fixture.frames[2].id)
        let changes: [(inout VisualApproval) -> Void] = [
            { $0.sha256 = String($0.sha256.reversed()) },
            { $0.frameID = other },
            { $0.capturedAt += 1 },
            { $0.displayID = 2 },
        ]
        let server = fixture.server()

        for change in changes {
            try await fixture.approve(frame, change: change)
            for second in [2.0, 3.0] {
                #expect(try await screenImage(server, ["at": fixture.at(second)]).isUnavailable)
            }
            #expect(fixture.ledger.waiting.isEmpty)
        }

        try await fixture.approve(frame)
        #expect(try await screenImage(server, ["at": fixture.at(2)]).images.count == 1)
    }

    @Test(arguments: [AIApp.claudeDesktop, .codex])
    func aStillGoesOnlyToTheCurrentRegistrationOfItsApp(client: AIApp) async throws {
        let fixture = try await VisualFixture.make(client: client)
        defer { fixture.remove() }
        let folder = fixture.folder
        let approval = try await fixture.approve(fixture.frames[1])
        let server = fixture.server()
        let ask = ["at": fixture.at(2)]
        let named = fixture.otherClient == .codex ? "codex" : "claude-desktop"
        _ = await server.handle(
            Data(
                (#"{"jsonrpc":"2.0","id":1,"method":"initialize","params":{"clientInfo":{"name":""#
                    + named + #""}}}"#).utf8
            )
        )

        let renewed = UUID()
        try VisualFixture.register(renewed, as: client, in: folder)
        #expect(try await screenImage(server, ask).isUnavailable)
        #expect(try await screenImage(fixture.server(registration: renewed), ask).isUnavailable)

        try VisualFixture.register(nil, as: client, in: folder)
        #expect(try await screenImage(server, ask).isUnavailable)

        try VisualFixture.register(fixture.registration, as: fixture.otherClient, in: folder)
        #expect(try await screenImage(server, ask).isUnavailable)

        try VisualFixture.register(fixture.registration, as: client, in: folder)
        #expect(try await screenImage(server, ask).isUnavailable)

        try VisualFixture.register(nil, as: fixture.otherClient, in: folder)
        let owner = folder.appendingPathComponent("mcp-\(client.rawValue).json")
        let aside = folder.appendingPathComponent("registration-aside.json")
        try FileManager.default.moveItem(at: owner, to: aside)
        try FileManager.default.createSymbolicLink(at: owner, withDestinationURL: aside)
        #expect(try await screenImage(server, ask).isUnavailable)
        try FileManager.default.removeItem(at: owner)
        try FileManager.default.moveItem(at: aside, to: owner)
        #expect(fixture.ledger.waiting == [approval])
        #expect(fixture.opens.value == 0)

        let leaving = fixture.server(whileDecoding: {
            _ = try? VisualFixture.register(nil, as: client, in: folder)
        })
        #expect(try await screenImage(leaving, ask).isUnavailable)
        #expect(fixture.ledger.waiting == [approval])

        try VisualFixture.register(fixture.registration, as: client, in: folder)
        #expect(try await screenImage(server, ask).images.count == 1)
    }

    @Test func aSharedStillIsCountedByItsPictureSizeInTheActivityReceipt() async throws {
        let fixture = try await VisualFixture.make()
        defer { fixture.remove() }
        try await fixture.approve(fixture.frames[1])
        let server = MCPServer(
            queries: fixture.queries(),
            activity: MCPActivity(dataDirectory: fixture.folder),
            visual: VisualSharing(registration: fixture.registration, approvals: fixture.ledger)
        )

        let reply = try await screenImage(server, ["at": fixture.at(2)])

        let image = try #require(reply.images.first)
        let size = try #require(visualPixelSize(image))
        let status = try #require(try ClaudeStatusFile.read(in: fixture.folder))
        let tally = try #require(status.receipt?.tools[VisualTool.name])
        #expect(tally.calls == 1)
        #expect(tally.bytes == reply.text.utf8.count + size.width * size.height * 4 / 750)
        #expect(tally.bytes < reply.bytes)
        let saved = try Data(contentsOf: ClaudeStatusFile.url(in: fixture.folder))
        #expect(saved.count < 2_000)
    }
}
