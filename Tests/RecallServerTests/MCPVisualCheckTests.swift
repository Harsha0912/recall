import CoreGraphics
import CoreText
import Foundation
import ImageIO
import Testing

@testable import RecallServer

private struct Pixels {
    let width: Int
    let height: Int
    let gray: [UInt8]

    init?(_ image: CGImage, width: Int? = nil, height: Int? = nil) {
        let w = width ?? image.width
        let h = height ?? image.height
        var buffer = [UInt8](repeating: 255, count: w * h)
        guard
            let context = CGContext(
                data: &buffer,
                width: w,
                height: h,
                bitsPerComponent: 8,
                bytesPerRow: w,
                space: CGColorSpaceCreateDeviceGray(),
                bitmapInfo: CGImageAlphaInfo.none.rawValue
            )
        else { return nil }
        context.interpolationQuality = .high
        context.draw(image, in: CGRect(x: 0, y: 0, width: w, height: h))
        self.width = w
        self.height = h
        gray = buffer
    }

    init?(png: Data, scale: Double = 1) {
        guard let source = CGImageSourceCreateWithData(png as CFData, nil),
            let image = CGImageSourceCreateImageAtIndex(source, 0, nil)
        else { return nil }
        self.init(
            image,
            width: Int((Double(image.width) * scale).rounded()),
            height: Int((Double(image.height) * scale).rounded())
        )
    }

    func ink(_ x: Int, _ y: Int) -> Double { 1 - Double(gray[y * width + x]) / 255 }

    func glyphs() -> [(x: ClosedRange<Int>, y: ClosedRange<Int>)] {
        var runs: [ClosedRange<Int>] = []
        var start: Int?
        for x in 0...width {
            let used = x < width && (0..<height).contains { ink(x, $0) > 0.5 }
            if used, start == nil { start = x }
            if !used, let first = start {
                runs.append(first...(x - 1))
                start = nil
            }
        }
        return runs.compactMap { run in
            let rows = (0..<height).filter { y in run.contains { ink($0, y) > 0.5 } }
            guard let top = rows.first, let bottom = rows.last else { return nil }
            return (run, top...bottom)
        }
    }

    func shape(_ box: (x: ClosedRange<Int>, y: ClosedRange<Int>), height rows: Int) -> [Double] {
        let columns = 12
        let side = Double(box.y.count) / Double(rows)
        let left = Double(box.x.lowerBound + box.x.upperBound + 1) / 2 - side * Double(columns) / 2
        var cells = [Double](repeating: 0, count: columns * rows)
        for row in 0..<rows {
            for column in 0..<columns {
                var sum = 0.0
                var count = 0.0
                for sy in 0..<3 {
                    for sx in 0..<3 {
                        let x = Int(left + (Double(column) + (Double(sx) + 0.5) / 3) * side)
                        let y = Int(
                            Double(box.y.lowerBound) + (Double(row) + (Double(sy) + 0.5) / 3) * side
                        )
                        if x >= 0, x < width, y >= 0, y < height { sum += ink(x, y) }
                        count += 1
                    }
                }
                cells[row * columns + column] = sum / count
            }
        }
        return cells
    }
}

private let referenceShapes: [(Character, [Double])] = "0123456789".compactMap { digit in
    let font = CTFontCreateWithName("Menlo-Bold" as CFString, 200, nil)
    let line = CTLineCreateWithAttributedString(
        NSAttributedString(
            string: String(digit),
            attributes: [
                NSAttributedString.Key(kCTFontAttributeName as String): font,
                NSAttributedString.Key(kCTForegroundColorFromContextAttributeName as String): true,
            ]
        )
    )
    guard
        let context = CGContext(
            data: nil,
            width: 220,
            height: 260,
            bitsPerComponent: 8,
            bytesPerRow: 0,
            space: CGColorSpaceCreateDeviceGray(),
            bitmapInfo: CGImageAlphaInfo.none.rawValue
        )
    else { return nil }
    context.setFillColor(gray: 1, alpha: 1)
    context.fill(CGRect(x: 0, y: 0, width: 220, height: 260))
    context.setFillColor(gray: 0, alpha: 1)
    context.textPosition = CGPoint(x: 30, y: 60)
    CTLineDraw(line, context)
    guard let image = context.makeImage(), let pixels = Pixels(image),
        let box = pixels.glyphs().first
    else { return nil }
    return (digit, pixels.shape(box, height: 16))
}

private func readCardDigits(_ png: Data, scale: Double = 1) -> String? {
    guard let pixels = Pixels(png: png, scale: scale) else { return nil }
    var digits = ""
    for box in pixels.glyphs() {
        let shape = pixels.shape(box, height: 16)
        let best = referenceShapes.min { a, b in
            zip(a.1, shape).reduce(0) { $0 + pow($1.0 - $1.1, 2) }
                < zip(b.1, shape).reduce(0) { $0 + pow($1.0 - $1.1, 2) }
        }
        guard let best else { return nil }
        digits.append(best.0)
    }
    return digits
}

private struct CheckReply {
    let status: String?
    let kind: String?
    let note: String?
    let card: Data?
    let raw: Data
    let error: String?
}

private func checkCall(_ server: any VisualEndpoint, _ arguments: [String: Any] = [:])
    async throws -> CheckReply
{
    let (reply, raw) = try await visualRPC(
        server,
        method: "tools/call",
        params: ["name": VisualCheckTool.name, "arguments": arguments]
    )
    let result = try #require(reply["result"] as? [String: Any])
    let blocks = try #require(result["content"] as? [[String: Any]])
    let text = try #require(blocks.first?["text"] as? String)
    if result["isError"] as? Bool == true {
        return CheckReply(status: nil, kind: nil, note: nil, card: nil, raw: raw, error: text)
    }
    let note = try #require(
        try JSONSerialization.jsonObject(with: Data(text.utf8)) as? [String: Any]
    )
    var card: Data?
    if blocks.count == 2 {
        #expect(blocks[1]["type"] as? String == "image")
        #expect(blocks[1]["mimeType"] as? String == "image/png")
        card = Data(base64Encoded: try #require(blocks[1]["data"] as? String))
    }
    #expect(blocks.count <= 2)
    return CheckReply(
        status: note["status"] as? String,
        kind: note["kind"] as? String,
        note: note["note"] as? String,
        card: card,
        raw: raw,
        error: nil
    )
}

private func readCard(_ server: any VisualEndpoint) async throws -> String {
    let card = try #require(try await checkCall(server).card)
    return try #require(readCardDigits(card))
}

struct MCPVisualCheckTests {
    @Test func aClientWithFullAccessReadsAGeneratedCardAndConfirmsOnlyWithTheDrawnDigits()
        async throws
    {
        let fixture = try await VisualFixture.make(frames: 1)
        defer { fixture.remove() }
        fixture.trust.access.update { $0 = .full(UUID()) }
        let server = try fixture.server()
        let session = server.channel.connection.recipient.session
        #expect(try await visualToolNames(server).contains(VisualCheckTool.name))

        let issued = try await checkCall(server)
        #expect(issued.kind == "image_check_card")
        let card = try #require(issued.card)
        #expect(MCPServer.releasedScreenAttempt(in: issued.raw) == nil)
        let text = String(decoding: issued.raw, as: UTF8.self)
        let read = try #require(readCardDigits(card))
        #expect(read.count == 6)
        #expect(!text.contains(read))
        guard case .issued = fixture.gate.checkResults[session] else {
            Issue.record("not issued")
            return
        }

        let confirmed = try await checkCall(server, ["answer": read])
        #expect(confirmed.status == "confirmed")
        #expect(confirmed.note?.contains("doesn’t show that a recording exists") == true)
        guard case .confirmed = fixture.gate.checkResults[session] else {
            Issue.record("not confirmed")
            return
        }
        #expect(try await checkCall(server, ["answer": read]).status == "no_card")
        #expect(fixture.opens.value == 0)
        #expect(fixture.user.requests.value.isEmpty)
    }

    @Test func cardsAreFreshPlainlyReadableAtFullAndHalfSizeAndKeepTheirDigitsInPixels()
        async throws
    {
        var seen: Set<String> = []
        let fixed = [
            "012345", "678901", "234567", "890123", "000000", "111111", "888888", "101010",
            "007007", "711117", "080808", "969696",
        ]
        for code in fixed + (0..<20).map({ _ in VisualCheckCard.code() }) {
            let png = try #require(VisualCheckCard.png(code))
            #expect(readCardDigits(png) == code, "full \(code)")
            #expect(readCardDigits(png, scale: 0.5) == code, "half \(code)")
            #expect(!String(decoding: png, as: UTF8.self).contains(code))
            seen.insert(code)
            let pixels = try #require(Pixels(png: png))
            #expect(pixels.width == VisualCheckCard.width)
            #expect(pixels.height == VisualCheckCard.height)
            let margin = 24
            let border = (0..<pixels.height).flatMap { y in
                (0..<pixels.width).filter { x in
                    x < margin || y < margin || x >= pixels.width - margin
                        || y >= pixels.height - margin
                }.map { pixels.gray[y * pixels.width + $0] }
            }
            #expect(border.allSatisfy { $0 == 255 })
            #expect(pixels.gray.min() == 0)
            #expect(pixels.glyphs().count == 6)
        }
        #expect(seen.count > 20)
        #expect(VisualCheckCard.png("12345") == nil)
        #expect(VisualCheckCard.png("12345a") == nil)
        #expect(VisualCheckCard.png("1234567") == nil)
        let font = try #require(VisualCheckCard.font())
        let url = try #require(CTFontCopyAttribute(font, kCTFontURLAttribute) as? URL)
        #expect(url.path.hasPrefix("/System/Library/Fonts/"))
    }

    @Test func aWrongAnswerSpendsTheCardAndAnotherSessionCannotAnswerIt() async throws {
        let fixture = try await VisualFixture.make(frames: 1)
        defer { fixture.remove() }
        fixture.trust.access.update { $0 = .full(UUID()) }
        let server = try fixture.server()
        let other = try fixture.server()
        let read = try await readCard(server)
        #expect(try await checkCall(other, ["answer": read]).status == "no_card")
        let wrong = read == "000000" ? "111111" : "000000"
        #expect(try await checkCall(server, ["answer": wrong]).status == "not_confirmed")
        #expect(try await checkCall(server, ["answer": read]).status == "no_card")
        let session = server.channel.connection.recipient.session
        guard case .mismatched = fixture.gate.checkResults[session] else {
            Issue.record("not mismatched")
            return
        }
        #expect(fixture.gate.checkResults[other.channel.connection.recipient.session] == nil)

        let first = try await readCard(server)
        let second = try await readCard(server)
        if first != second {
            #expect(try await checkCall(server, ["answer": first]).status == "not_confirmed")
            #expect(try await checkCall(server, ["answer": second]).status == "no_card")
        }

        #expect(try await checkCall(server, ["answer": "12"]).error != nil)
        #expect(try await checkCall(server, ["answer": "1234567"]).error != nil)
        #expect(try await checkCall(server, ["at": "2026-01-01T00:00:00Z"]).error != nil)
    }

    @Test func reviewModeLockingAndUnregisteredSessionsSendNoCard() async throws {
        let fixture = try await VisualFixture.make(frames: 1)
        defer { fixture.remove() }
        let server = try fixture.server()
        let review = try await checkCall(server)
        #expect(review.status == "review_required")
        #expect(review.card == nil)
        #expect(fixture.user.requests.value.isEmpty)

        fixture.trust.access.update { $0 = .full(UUID()) }
        fixture.locked.update { $0 = true }
        let locked = try await checkCall(server)
        #expect(locked.status == "unavailable")
        #expect(locked.card == nil)
        fixture.locked.update { $0 = false }

        fixture.trust.access.update { $0 = nil }
        #expect(try await checkCall(server).status == "unavailable")
        fixture.trust.access.update { $0 = .full(UUID()) }
        fixture.trust.owners.update { $0 = [:] }
        #expect(try await checkCall(server).card == nil)
        #expect(fixture.opens.value == 0)
    }

    @Test func revokingReplacingOrEndingTheGrantVoidsAnOpenCard() async throws {
        let fixture = try await VisualFixture.make(frames: 1)
        defer { fixture.remove() }
        let grant = UUID()
        fixture.trust.access.update { $0 = .full(grant) }
        let server = try fixture.server()
        let session = server.channel.connection.recipient.session

        var read = try await readCard(server)
        fixture.gate.permissionChanged(registration: fixture.registration)
        #expect(fixture.gate.checkResults[session] == nil)
        #expect(try await checkCall(server, ["answer": read]).status == "no_card")

        read = try await readCard(server)
        fixture.trust.access.update { $0 = .full(UUID()) }
        #expect(try await checkCall(server, ["answer": read]).status == "no_card")

        read = try await readCard(server)
        fixture.gate.revoke(session: session)
        #expect(fixture.gate.checkResults.isEmpty)
        #expect(try await checkCall(server, ["answer": read]).status == "no_card")

        let next = try fixture.server()
        read = try await readCard(next)
        fixture.gate.disconnect(next.channel.connection)
        #expect(fixture.gate.checkResults.isEmpty)
        #expect(try await checkCall(next, ["answer": read]).status == "no_card")

        let last = try fixture.server()
        read = try await readCard(last)
        fixture.gate.revokeAll()
        #expect(try await checkCall(last, ["answer": read]).status == "no_card")
    }

    @Test func anUnansweredCardExpiresAndCardsShareTheRequestLimit() async throws {
        var limits = VisualFixture.limits
        limits.check = .milliseconds(50)
        limits.requests = 2
        let fixture = try await VisualFixture.make(frames: 1, limits: limits)
        defer { fixture.remove() }
        fixture.trust.access.update { $0 = .full(UUID()) }
        let server = try fixture.server()
        let session = server.channel.connection.recipient.session
        let read = try await readCard(server)
        fixture.user.now.update { $0 += .milliseconds(120) }
        guard case .expired = fixture.gate.checkResults[session] else {
            Issue.record("not expired")
            return
        }
        #expect(try await checkCall(server, ["answer": read]).status == "no_card")
        #expect(try await checkCall(server).card != nil)
        #expect(try await checkCall(server).status == "unavailable")
    }

    @Test func textOnlyServersNeitherListNorRunTheCheck() async throws {
        let fixture = try await VisualFixture.make(frames: 1)
        defer { fixture.remove() }
        fixture.trust.access.update { $0 = .full(UUID()) }
        let plain = MCPServer(queries: fixture.queries())
        #expect(try await visualToolNames(plain) == MCPTools.names)
        let asked = try await visualRPC(
            plain,
            method: "tools/call",
            params: ["name": VisualCheckTool.name, "arguments": [:]]
        )
        let error = try #require(asked.reply["error"] as? [String: Any])
        #expect(error["code"] as? Int == -32_602)
        #expect(asked.reply["result"] == nil)
        #expect(fixture.gate.checkResults.isEmpty)
    }

    @Test func aCardAnsweredWhileLockedLeavesNoStaleResultAndReconnectStartsClean() async throws {
        let fixture = try await VisualFixture.make(frames: 1)
        defer { fixture.remove() }
        fixture.trust.access.update { $0 = .full(UUID()) }
        let server = try fixture.server()
        let session = server.channel.connection.recipient.session
        let read = try await readCard(server)
        fixture.locked.update { $0 = true }
        #expect(try await checkCall(server, ["answer": read]).status == "no_card")
        fixture.locked.update { $0 = false }
        #expect(fixture.gate.checkResults[session] == nil)
        #expect(try await checkCall(server, ["answer": read]).status == "no_card")

        let again = try await readCard(server)
        #expect(try await checkCall(server, ["answer": again]).status == "confirmed")
        fixture.trust.access.update { $0 = .full(UUID()) }
        fixture.gate.permissionChanged(registration: fixture.registration)
        #expect(fixture.gate.checkResults[session] == nil)

        let reconnect = try fixture.server()
        #expect(fixture.gate.checkResults[reconnect.channel.connection.recipient.session] == nil)
        let restarted = try await VisualFixture.make(frames: 1)
        defer { restarted.remove() }
        #expect(restarted.gate.checkResults.isEmpty)
    }

    @Test func cardChangesNotifyTheAppWithoutAnotherCall() async throws {
        let registration = UUID()
        let trust = TestTrust(owners: [registration: "t3"])
        trust.access.update { $0 = .full(UUID()) }
        let locked = VisualLocks(false)
        let changes = VisualLocks(0)
        var limits = VisualLimits()
        limits.check = .milliseconds(60)
        let now = VisualLocks(ContinuousClock.now)
        let gate = VisualGate(
            trust: trust,
            origin: TestOrigin(),
            locked: { locked.value },
            limits: limits,
            sessionsChanged: { changes.update { $0 += 1 } },
            clock: { now.value }
        )
        let connection = try gate.attest(
            VisualFixture.evidence(registration: registration, observedAt: now.value)
        ).get()
        func waitForChange(after count: Int) async -> Bool {
            for _ in 0..<200 {
                if changes.value > count { return true }
                try? await Task.sleep(for: .milliseconds(10))
            }
            return false
        }

        var before = changes.value
        #expect(gate.issueCheck("111111", on: connection) == .issued)
        #expect(changes.value == before + 1)
        before = changes.value
        now.update { $0 += limits.check }
        #expect(await waitForChange(after: before))
        guard case .expired = gate.checkResults[connection.recipient.session] else {
            Issue.record("not expired")
            return
        }

        #expect(gate.issueCheck("222222", on: connection) == .issued)
        before = changes.value
        locked.update { $0 = true }
        #expect(gate.answerCheck("222222", on: connection) == .noCard)
        #expect(changes.value == before + 1)
        locked.update { $0 = false }
        #expect(gate.checkResults[connection.recipient.session] == nil)

        #expect(gate.issueCheck("333333", on: connection) == .issued)
        before = changes.value
        gate.dropCheck(on: connection)
        #expect(changes.value == before + 1)
        #expect(gate.checkResults[connection.recipient.session] == nil)
        gate.dropCheck(on: connection)
        #expect(changes.value == before + 1)

        #expect(gate.issueCheck("444444", on: connection) == .issued)
        #expect(gate.answerCheck("444444", on: connection) == .confirmed)
        before = changes.value
        now.update { $0 += limits.check }
        try await Task.sleep(for: .milliseconds(800))
        #expect(changes.value == before)
        guard case .confirmed = gate.checkResults[connection.recipient.session] else {
            Issue.record("not confirmed")
            return
        }
    }
}
