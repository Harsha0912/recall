import Foundation
import Testing

@testable import RecallServer

struct MCPVisualIntervalTests {
    @Test func aBriefChangeHalfwayThroughUnevenCoverageReachesThePreviewAndReply() async throws {
        let fixture = try await VisualFixture.make(
            frames: 5,
            spacing: 1,
            width: 384,
            height: 128,
            limits: VisualLimits()
        )
        defer {
            fixture.user.gate.update { $0 = nil }
            fixture.remove()
        }
        let ids = fixture.frames.compactMap(\.id)
        try #require(ids.count == 5)
        try #require(fixture.frames.map(\.capturedAt) == (0..<5).map { fixture.start + Double($0) })
        let server = try fixture.server()
        defer { fixture.gate.disconnect(server.channel.connection) }

        func check(until: TimeInterval, unproven: [Int], expected: [Int]) async throws {
            fixture.origin.surfaces.update { surfaces in
                surfaces = [:]
                for index in unproven { surfaces[ids[index]] = .unproven }
            }
            for frame in fixture.frames {
                try fixture.approve(frame)
            }
            let span = ["since": fixture.at(0), "until": fixture.at(until)]
            let reply = try await screenImage(server, span)
            let pending = try #require(fixture.user.requests.value.last)
            #expect(fixture.gate.status(attempt: pending.attempt) == .delivered)
            #expect(pending.candidates == expected.map { ids[$0] })
            #expect(reply.note?["continuous"] as? Bool == false)
            #expect(reply.note?["requested"] as? [String: String] == span)
            let times = expected.map { fixture.at(Double($0)) }
            #expect(reply.stills.compactMap { $0["capturedAt"] as? String } == times)
            #expect(
                reply.stills.compactMap { $0["offsetMs"] as? Int } == expected.map { $0 * 1000 }
            )
            let positions = try reply.images.map { image in
                let pixels = try #require(RegionPixels(jpeg: image))
                let dark = (0..<5).filter { index in
                    pixels.isDark(left: Double(40 + 64 * index), top: 56, side: 16)
                }
                try #require(dark.count == 1)
                return try #require(dark.first)
            }
            #expect(positions == expected)
        }

        try await check(until: 5, unproven: [3], expected: [0, 2, 4])
        try await check(until: 4.5, unproven: [1], expected: [0, 2, 4])
        try await check(until: 5, unproven: [2], expected: [0, 1, 4])
        try await check(until: 2, unproven: [], expected: [0, 1])
        try await check(until: 5, unproven: [2, 3], expected: [0, 1, 4])
        let missing = try await screenImage(
            server,
            ["since": fixture.at(2), "until": fixture.at(4)]
        )
        #expect(missing.isUnavailable)
        #expect(fixture.user.requests.value.count == 5)
    }
}
