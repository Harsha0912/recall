import CoreGraphics
import Foundation
import RecallCore
import RecallStorage
import Testing

@testable import RecallScreen
@testable import RecallServer

struct MarkedScreenImageTests {
    @Test func aMarkedIntervalCanReadSavedFramesFromTheSteadyRecorder() async throws {
        let fixture = try await VisualFixture.make(
            frames: 0,
            moments: { start in
                [VisualFixture.moment(at: start - 1, until: start + 32)]
            }
        )
        defer { fixture.remove() }
        let files = VisualFixture.media(fixture.folder, fixture.mediaKey)
        let context = CaptureContext(
            config: RecallConfig(dataDirectory: fixture.folder),
            hardware: .heavy,
            database: fixture.database,
            mediaFiles: files
        )
        let recorder = FrameRecorder(
            context: context,
            source: SilentFrameSource(),
            frontWindow: NoFrontWindowCheck(),
            now: { [start = fixture.start] in start + 31 }
        )
        var control = RecordingState()
        control.visualTrial = VisualTrial(steadySampling: true)
        await recorder.apply(control)
        try await recorder.start()
        let screen = CGRect(x: 0, y: 0, width: 320, height: 192)
        let editor = OnScreenWindow(windowID: 1, processID: 10, title: "Canvas", frame: screen)
        let apps =
            [ScreenApp(processID: 10, bundleID: VisualFixture.bundleID)]
            + (1...150).map { ScreenApp(processID: 100 + $0, bundleID: "org.example.helper\($0)") }
            + [ScreenApp(processID: 300, bundleID: "")]
        let plan = CaptureFilterPlan.make(
            apps: apps,
            windows: [ScreenWindow(windowID: 1, processID: 10, title: "Canvas", frame: screen)],
            exclusions: .defaults,
            ownProcessID: 11,
            recordingEvidence: true
        )
        let clock = ContinuousClock.now
        let flow = FrameFlow(
            maxFramesPerSecond: 1,
            displays: 1,
            exclusions: .defaults,
            ledger: FrameLedger(),
            listWindows: { [editor] in [editor] },
            now: { clock + .seconds(30) }
        )
        await flow.started(plan: plan, displays: [1])
        for index in 0..<28 {
            let buffer = try #require(
                PixelBuffers.make(width: 320, height: 192) { canvas in
                    canvas.setFillColor(gray: 0, alpha: 1)
                    canvas.fill(CGRect(x: index * 8, y: 20, width: 80, height: 80))
                }
            )
            let frame = ScreenFrame(
                pixelBuffer: buffer,
                capturedAt: fixture.start + Double(index) + 0.1234,
                displayID: 1,
                heldAt: clock + .seconds(index)
            )
            _ = flow.arrived(frame, onDisplayAt: screen)
            let released = await flow.surveyed(
                startedAt: frame.heldAt + .milliseconds(100),
                plan: plan,
                displays: [1]
            ) { _ in true }.released
            let kept = try #require(released.first)
            await recorder.handle(CheckedFrame(frame: kept, blockedBy: nil))
        }
        let start = fixture.start
        let since = start + 1
        let end = start + 27
        let args = ["since": VisualTool.stamp(since), "until": VisualTool.stamp(end)]
        let gate = VisualGate(
            trust: fixture.trust,
            origin: VisualCoverageOrigin(),
            locked: { false },
            limits: VisualFixture.limits,
            clock: { clock }
        )
        fixture.trust.access.update { $0 = .full(UUID()) }
        let connection = try gate.attest(
            VisualFixture.evidence(registration: fixture.registration, observedAt: clock)
        ).get()
        let channel = VisualChannel(gate: gate, connection: connection)
        let server = VisualRelay(
            server: MCPServer(queries: fixture.queries(), visual: channel),
            channel: channel,
            release: .whole
        )
        let unsaved = try await screenImage(server, args)
        #expect(unsaved.isUnavailable)
        #expect(gate.lookupIssues == [connection.recipient.session: .noMatch])
        let pending = await recorder.saveBuffered(capturedIn: [since...end])
        await pending?.value
        let rows = try fixture.database.video.frames(from: start, to: end + 1)
        #expect(rows.count == 28)
        #expect(try #require(rows.first).capturedAt < since)
        #expect(try #require(rows.last).capturedAt > end)
        let result = try await screenImage(server, args)
        await recorder.stop()
        try #require(result.images.count == 3)
        #expect(gate.lookupIssues.isEmpty)
        for jpeg in result.images {
            #expect(try #require(visualPixelSize(jpeg)).width == 320)
        }
        let at = try #require(result.stills.first?["capturedAt"] as? String)
        #expect(result.stills.compactMap { $0["offsetMs"] as? Int } == [124, 12_124, 25_124])
        let before = try await screenImage(server, ["at": VisualTool.stamp(start + 1.123)])
        #expect(before.isUnavailable && before.text == unsaved.text)
        #expect(gate.lookupIssues == [connection.recipient.session: .unverified])
        let selected = try await screenImage(server, ["at": at, "display": 1])
        #expect(selected.images.first == result.images.first)
        #expect(gate.lookupIssues.isEmpty)
        let edge = try await screenImage(
            server,
            [
                "since": VisualTool.stamp(start + 1.123),
                "until": VisualTool.stamp(start + 1.124),
            ]
        )
        #expect(edge.images == [try #require(result.images.first)])
        #expect(edge.stills.first?["capturedAt"] as? String == VisualTool.stamp(start + 1.124))
        #expect(edge.stills.first?["offsetMs"] as? Int == 1)
        let explanation = try #require(edge.note?["boundaries"] as? String)
        #expect(explanation.contains("rounds up"))
        try fixture.configure(#"{"claudeHiddenBundleIDs":["org.example.helper99"]}"#)
        let hidden = try await screenImage(server, args)
        #expect(hidden.isUnavailable && hidden.text == unsaved.text)
        #expect(hidden.request == nil)
        #expect(!fixture.hasPlaintextMedia)
    }
}

@Test func imageLookupTimesRoundUpOnlyBetweenMilliseconds() throws {
    let base = try #require(VisualTool.exactTime("2026-08-02T23:59:59Z"))
    for (seconds, expected) in [
        (0.0, "2026-08-02T23:59:59.000Z"),
        (0.123, "2026-08-02T23:59:59.123Z"),
        (0.1234, "2026-08-02T23:59:59.124Z"),
        (0.1236, "2026-08-02T23:59:59.124Z"),
        (0.9999, "2026-08-03T00:00:00.000Z"),
    ] {
        let capture = base.addingTimeInterval(seconds)
        let stamp = VisualTool.stamp(VisualTool.lookupTime(for: capture))
        #expect(stamp == expected)
        let at = try #require(VisualTool.exactTime(stamp))
        #expect(at >= capture && at.timeIntervalSince(capture) < 0.001)
    }
}
