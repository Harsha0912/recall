import AppKit
import SwiftUI
import Testing
import UniformTypeIdentifiers

@testable import RecallApp

@MainActor
private final class ReceiptSink: ShareApprovalSink {
    var recorded: [ShareSubmission] = []
    var revoked: [ShareSubmission] = []
    var replies: [ShareHandoff] = []
    var holding = false
    var answer = ShareEnding.withdrawn
    private var held: [CheckedContinuation<ShareHandoff, Never>] = []
    private var watchers: [UUID: CheckedContinuation<ShareEnding, Never>] = [:]

    var waiting: Int { held.count }

    func record(_ submission: ShareSubmission) async -> ShareHandoff {
        recorded.append(submission)
        if holding {
            return await withCheckedContinuation { held.append($0) }
        }
        return replies.isEmpty ? confirmed : replies.removeFirst()
    }

    func reply(_ handoff: ShareHandoff) async throws {
        try #require(!held.isEmpty)
        held.removeFirst().resume(returning: handoff)
        await settle()
    }

    func revoke(_ submission: ShareSubmission) -> ShareEnding {
        revoked.append(submission)
        watchers.removeValue(forKey: submission.id)?.resume(returning: answer)
        return answer
    }

    func ending(of submission: ShareSubmission) async -> ShareEnding {
        await withCheckedContinuation { watchers[submission.id] = $0 }
    }

    func end(_ submission: ShareSubmission, _ ending: ShareEnding) async throws {
        let waiting = watchers.removeValue(forKey: submission.id)
        let watcher = try #require(waiting)
        watcher.resume(returning: ending)
        await settle()
    }

    func drain() {
        while !held.isEmpty {
            held.removeFirst().resume(returning: .refused(.failed))
        }
        for watcher in watchers.values {
            watcher.resume(returning: .withdrawn)
        }
        watchers.removeAll()
    }
}

extension ShareApprovalModel {
    @discardableResult
    fileprivate func approve(_ shown: ShareFingerprint) -> Bool {
        approve(shown, presentation: presentation)
    }
}

@MainActor
private func settle() async {
    for _ in 0..<20 {
        await Task.yield()
    }
}

private struct BrokenClock: Error {}

@MainActor
private final class Clock {
    private var sleepers: [(id: UUID, sleeper: CheckedContinuation<Void, any Error>)] = []
    private(set) var waits: [Duration] = []

    func wait(_ duration: Duration) async throws {
        waits.append(duration)
        let id = UUID()
        try await withTaskCancellationHandler {
            try await withCheckedThrowingContinuation { sleepers.append((id, $0)) }
        } onCancel: {
            Task { @MainActor in self.wake(id) }
        }
    }

    func fire() async throws {
        await settle()
        try #require(sleepers.count == 1)
        sleepers.removeFirst().sleeper.resume()
        await settle()
    }

    private func wake(_ id: UUID) {
        sleepers.first { $0.id == id }?.sleeper.resume(throwing: CancellationError())
        sleepers.removeAll { $0.id == id }
    }

    func drain() {
        while !sleepers.isEmpty {
            sleepers.removeFirst().sleeper.resume(throwing: CancellationError())
        }
    }
}

private let moment = Date(timeIntervalSince1970: 1_800_000_000)
private let later = moment.addingTimeInterval(2)
private let registration = UUID(uuid: (0x5E, 0xED, 0, 0, 0, 0, 0x40, 0, 0x80, 0, 0, 0, 0, 0, 0, 1))
private let sRGB = CGColorSpace(name: CGColorSpace.sRGB) ?? CGColorSpaceCreateDeviceRGB()
private let assistant = ShareRecipient(
    name: "Claude Desktop",
    registration: registration,
    pairing: "K7QF-M2PX",
    code: "K7QD"
)
private let confirmed = ShareHandoff.confirmed(until: .distantFuture)

private func labelled(
    launcher: String? = nil,
    pairing: String? = "K7QF-M2PX",
    code: String? = "K7QD"
) -> ShareRecipient {
    ShareRecipient(
        name: "Claude Desktop",
        registration: registration,
        launcher: launcher,
        pairing: pairing,
        code: code
    )
}
private let deadline = moment.addingTimeInterval(60)

@MainActor
private func approved(_ material: ShareMaterial) -> ShareApprovalState {
    .approved(material, until: deadline)
}

@MainActor
private func makeModel(_ sink: ReceiptSink, clock: Clock) -> ShareApprovalModel {
    ShareApprovalModel(sink: sink, wait: clock.wait, now: { moment })
}

private func image(
    width: Int = 64,
    height: Int = 40,
    marked: Bool = false,
    noise: Bool = false,
    fill: (red: CGFloat, green: CGFloat, blue: CGFloat) = (1, 0, 1)
) -> CGImage {
    guard
        let context = CGContext(
            data: nil,
            width: width,
            height: height,
            bitsPerComponent: 8,
            bytesPerRow: 0,
            space: sRGB,
            bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue
        )
    else { preconditionFailure("Could not draw a synthetic image") }
    context.setFillColor(CGColor(srgbRed: fill.red, green: fill.green, blue: fill.blue, alpha: 1))
    context.fill(CGRect(x: 0, y: 0, width: width, height: height))
    if marked {
        context.setFillColor(CGColor(srgbRed: 0, green: 1, blue: 0, alpha: 1))
        context.fill(CGRect(x: 8, y: 8, width: 8, height: 8))
    }
    if noise, let data = context.data {
        let pixels = data.assumingMemoryBound(to: UInt8.self)
        var state: UInt64 = 0x9E37_79B9_7F4A_7C15
        for offset in 0..<(context.bytesPerRow * height) where offset % 4 != 3 {
            state = state &* 6_364_136_223_846_793_005 &+ 1_442_695_040_888_963_407
            pixels[offset] = UInt8(truncatingIfNeeded: state >> 56)
        }
    }
    guard let image = context.makeImage() else {
        preconditionFailure("Could not finish a synthetic image")
    }
    return image
}

private func encoded(_ image: CGImage, type: UTType, progressive: Bool = false) -> Data {
    let data = NSMutableData()
    guard
        let destination = CGImageDestinationCreateWithData(
            data,
            type.identifier as CFString,
            1,
            nil
        )
    else {
        Issue.record("Could not encode a synthetic image")
        return Data()
    }
    CGImageDestinationAddImage(
        destination,
        image,
        [
            kCGImageDestinationLossyCompressionQuality: 1.0,
            kCGImagePropertyJFIFDictionary: [kCGImagePropertyJFIFIsProgressive: progressive],
        ] as CFDictionary
    )
    #expect(CGImageDestinationFinalize(destination))
    return data as Data
}

private func jpeg(_ image: CGImage = image(), progressive: Bool = false) -> Data {
    let bytes = [UInt8](encoded(image, type: .jpeg, progressive: progressive))
    var kept: [UInt8] = [0xFF, 0xD8]
    var index = 2
    while bytes[index + 1] != 0xDA {
        let end = index + 2 + (Int(bytes[index + 2]) << 8 | Int(bytes[index + 3]))
        let marker = bytes[index + 1]
        let jfif = marker == 0xE0 && bytes[(index + 4)...].starts(with: Array("JFIF\0".utf8))
        if jfif || !(0xE1...0xFE).contains(marker) && marker != 0xE0 {
            kept += bytes[index..<end]
        }
        index = end
    }
    return Data(kept + bytes[index...])
}

private func inserting(_ segment: [UInt8], into data: Data, at offset: Int = 2) -> Data {
    let bytes = [UInt8](data)
    return Data(bytes[..<offset] + segment + bytes[offset...])
}

private func segment(_ marker: UInt8, in data: Data) -> Range<Int>? {
    let bytes = [UInt8](data)
    var index = 2
    while index + 3 < bytes.count {
        if bytes[index + 1] == marker {
            let length = Int(bytes[index + 2]) << 8 | Int(bytes[index + 3])
            return marker == 0xDA ? index..<(bytes.count - 2) : index..<(index + 2 + length)
        }
        guard bytes[index + 1] != 0xDA else { return nil }
        index += 2 + (Int(bytes[index + 2]) << 8 | Int(bytes[index + 3]))
    }
    return nil
}

private func still(
    _ frameID: Int64 = 1,
    at time: Date = moment,
    display: UInt32 = 1,
    data: Data = jpeg()
) throws -> ShareStill {
    try #require(ShareStill(frameID: frameID, displayID: display, capturedAt: time, jpeg: data))
}

private func material(
    time: Date = moment,
    recipient: ShareRecipient = assistant,
    frames: [ShareFrame]? = nil
) throws -> ShareMaterial {
    let fallback: [ShareFrame] = [
        .screen(try still()), .withheld(capturedAt: later, reason: .privacyRule),
    ]
    return try #require(
        ShareMaterial(time: time, recipient: recipient, frames: frames ?? fallback)
    )
}

private let cutRegion = ShareRegion(
    left: 350,
    top: 400,
    width: 400,
    height: 300,
    frameWidth: 1920,
    frameHeight: 1200
)

private func cut(_ region: ShareRegion?) throws -> Data {
    let pixels = try #require(region).pixels
    let scale = min(1, 768 / Double(max(pixels.width, pixels.height)))
    return jpeg(
        image(
            width: max(1, Int((Double(pixels.width) * scale).rounded())),
            height: max(1, Int((Double(pixels.height) * scale).rounded())),
            fill: (0, 0.6, 1)
        )
    )
}

private func part(
    outgoing: Data = jpeg(image(width: 768, height: 360, fill: (0, 0.6, 1))),
    context: Data = jpeg(image(width: 768, height: 480)),
    region: ShareRegion? = cutRegion,
    contextFrame: Int64 = 1
) throws -> SharePart {
    let region = try #require(region)
    let made = SharePart(
        outgoing: try still(data: outgoing),
        context: try still(contextFrame, data: context),
        region: region
    )
    return try #require(made)
}

private typealias Pixel = (red: Int, green: Int, blue: Int)

@MainActor
private struct Node {
    let object: AnyObject

    var role: NSAccessibility.Role? {
        let read: (() -> NSAccessibility.Role?)? = object.accessibilityRole
        return read?() ?? nil
    }

    var label: String? {
        let read: (() -> String?)? = object.accessibilityLabel
        return read?() ?? nil
    }

    var identifier: String? {
        let read: (() -> String)? = object.accessibilityIdentifier
        return read?()
    }

    var value: String? {
        let read: (() -> Any?)? = object.accessibilityValue
        return (read?() ?? nil) as? String
    }

    var frame: NSRect? {
        let read: (() -> NSRect)? = object.accessibilityFrame
        return read?()
    }

    var enabled: Bool {
        let read: (() -> Bool)? = object.isAccessibilityEnabled
        return read?() ?? false
    }

    var children: [Node] {
        let read: (() -> [any NSAccessibilityElementProtocol]?)? =
            object.accessibilityChildrenInNavigationOrder
        return ((read?() ?? nil) ?? []).map { Node(object: $0 as AnyObject) }
    }

    func press() -> Bool {
        let act: (() -> Bool)? = object.accessibilityPerformPress
        return act?() ?? false
    }
}

@MainActor
private final class Harness {
    let model: ShareApprovalModel
    let appearance: NSAppearance
    let window: NSWindow
    var host: NSHostingView<ShareApprovalView>

    init(_ model: ShareApprovalModel, appearance: NSAppearance.Name = .aqua) {
        _ = NSApplication.shared.perform(
            NSSelectorFromString("accessibilitySetValue:forAttribute:"),
            with: NSNumber(value: true),
            with: "AXEnhancedUserInterface"
        )
        self.model = model
        guard let resolved = NSAppearance(named: appearance) else {
            preconditionFailure("Unknown appearance")
        }
        self.appearance = resolved
        host = NSHostingView(rootView: ShareApprovalView(model: model))
        window = NSWindow(
            contentRect: NSRect(x: 0, y: 0, width: 560, height: 520),
            styleMask: [.titled],
            backing: .buffered,
            defer: true
        )
        window.isReleasedWhenClosed = false
        refresh()
    }

    func refresh() {
        host = NSHostingView(rootView: ShareApprovalView(model: model))
        host.appearance = appearance
        host.wantsLayer = true
        appearance.performAsCurrentDrawingAppearance {
            host.layer?.backgroundColor = NSColor.windowBackgroundColor.cgColor
        }
        window.contentView = host
        window.setContentSize(host.fittingSize)
        host.layoutSubtreeIfNeeded()
    }

    func key(_ characters: String, code: UInt16) {
        refresh()
        guard
            let event = NSEvent.keyEvent(
                with: .keyDown,
                location: .zero,
                modifierFlags: [],
                timestamp: 0,
                windowNumber: window.windowNumber,
                context: nil,
                characters: characters,
                charactersIgnoringModifiers: characters,
                isARepeat: false,
                keyCode: code
            )
        else {
            Issue.record("Could not make a key event")
            return
        }
        _ = window.performKeyEquivalent(with: event)
        host.layoutSubtreeIfNeeded()
    }

    func button(_ title: String) -> ShareButton? {
        refresh()
        return ShareApprovalView(model: model).buttons.first { $0.title == title }
    }

    func element(_ title: String) -> Node? {
        node { $0.role == .button && $0.label == title }
    }

    func node(_ matches: (Node) -> Bool) -> Node? {
        refresh()
        func search(_ nodes: [Node]) -> Node? {
            for node in nodes {
                if matches(node) { return node }
                if let found = search(node.children) { return found }
            }
            return nil
        }
        return search(
            (host.accessibilityChildrenInNavigationOrder() ?? []).map {
                Node(object: $0 as AnyObject)
            }
        )
    }

    func center(_ node: Node) -> NSPoint? {
        node.frame.map {
            host.convert(
                window.convertPoint(fromScreen: NSPoint(x: $0.midX, y: $0.midY)),
                from: nil
            )
        }
    }

    func hit(_ point: NSPoint) -> Node? {
        let screen = window.convertPoint(toScreen: host.convert(point, to: nil))
        guard let found = host.accessibilityHitTest(screen), !(found is NSView) else { return nil }
        return Node(object: found as AnyObject)
    }

    func click(_ point: NSPoint) async -> Bool {
        let pressed = hit(point)?.press() ?? false
        await settle()
        return pressed
    }

    @discardableResult
    func press(_ title: String) async throws -> Bool {
        let frame = try #require(element(title)?.frame)
        let screen = NSPoint(x: frame.midX, y: frame.midY)
        let point = host.convert(window.convertPoint(fromScreen: screen), from: nil)
        let found = try #require(hit(point))
        try #require(found.label == title)
        try #require(found.role == .button)
        return await click(point)
    }

    func rect(_ node: Node) -> CGRect? {
        node.frame.map { host.convert(window.convertFromScreen($0), from: nil) }
    }

    func pixels(_ name: String) throws -> (bytes: [UInt8], width: Int, height: Int, scale: CGFloat)
    {
        refresh()
        let rep = try #require(host.bitmapImageRepForCachingDisplay(in: host.bounds))
        host.cacheDisplay(in: host.bounds, to: rep)
        if let folder = ProcessInfo.processInfo.environment["RECALL_SHARE_RENDER_DIR"] {
            try #require(rep.representation(using: .png, properties: [:]))
                .write(to: URL(fileURLWithPath: folder).appendingPathComponent("\(name).png"))
        }
        let image = try #require(rep.cgImage)
        var bytes = [UInt8](repeating: 0, count: image.width * image.height * 4)
        let drawn = bytes.withUnsafeMutableBytes { buffer in
            guard
                let context = CGContext(
                    data: buffer.baseAddress,
                    width: image.width,
                    height: image.height,
                    bitsPerComponent: 8,
                    bytesPerRow: image.width * 4,
                    space: sRGB,
                    bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue
                )
            else { return false }
            context.draw(image, in: CGRect(x: 0, y: 0, width: image.width, height: image.height))
            return true
        }
        try #require(drawn)
        return (bytes, image.width, image.height, CGFloat(image.width) / host.bounds.width)
    }

    func render(_ name: String, bands: Int = 2) throws -> (bands: [Int], runs: Int) {
        refresh()
        let rep = try #require(host.bitmapImageRepForCachingDisplay(in: host.bounds))
        host.cacheDisplay(in: host.bounds, to: rep)
        if let folder = ProcessInfo.processInfo.environment["RECALL_SHARE_RENDER_DIR"] {
            try #require(rep.representation(using: .png, properties: [:]))
                .write(to: URL(fileURLWithPath: folder).appendingPathComponent("\(name).png"))
        }
        let image = try #require(rep.cgImage)
        let width = image.width
        let height = image.height
        var pixels = [UInt8](repeating: 0, count: width * height * 4)
        let drawn = pixels.withUnsafeMutableBytes { buffer in
            guard
                let context = CGContext(
                    data: buffer.baseAddress,
                    width: width,
                    height: height,
                    bitsPerComponent: 8,
                    bytesPerRow: width * 4,
                    space: sRGB,
                    bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue
                )
            else { return false }
            context.draw(image, in: CGRect(x: 0, y: 0, width: width, height: height))
            return true
        }
        #expect(drawn)
        var counts = [Int](repeating: 0, count: bands)
        var columns = [Bool](repeating: false, count: width)
        for y in 0..<height {
            for x in 0..<width {
                let offset = (y * width + x) * 4
                guard pixels[offset] > 200, pixels[offset + 1] < 60, pixels[offset + 2] > 200
                else { continue }
                columns[x] = true
                let place = x * bands * 10 / width
                guard (2...7).contains(place % 10) else { continue }
                counts[place / 10] += 1
            }
        }
        let runs = zip([false] + columns, columns).count { !$0 && $1 }
        return (counts, runs)
    }

    func close() {
        window.close()
    }
}

struct ShareApprovalTests {
    @Test func fingerprintCoversEveryShownOrBoundDetail() throws {
        let base = try material()
        #expect(try material().fingerprint == base.fingerprint)
        let variants = [
            try material(time: moment.addingTimeInterval(0.001)),
            try material(
                recipient: ShareRecipient(
                    name: "Codex",
                    registration: registration,
                    pairing: "K7QF-M2PX",
                    code: "K7QD"
                )
            ),
            try material(
                recipient: ShareRecipient(
                    name: "Claude Desktop",
                    registration: UUID(),
                    pairing: "K7QF-M2PX",
                    code: "K7QD"
                )
            ),
            try material(recipient: labelled(launcher: "com.example.client (ABCDE12345)")),
            try material(recipient: labelled(pairing: "ABCD-EFGH")),
            try material(recipient: labelled(code: "ZZZZ")),
            try material(recipient: labelled(pairing: nil)),
            try material(recipient: labelled(code: nil)),
            try material(recipient: labelled(launcher: "")),
            try material(recipient: labelled(code: "")),
            try material(frames: [
                .screen(still(data: jpeg(image(marked: true)))),
                .withheld(capturedAt: later, reason: .privacyRule),
            ]),
            try material(frames: [
                .screen(still(2)), .withheld(capturedAt: later, reason: .privacyRule),
            ]),
            try material(frames: [
                .screen(still(display: 2)), .withheld(capturedAt: later, reason: .privacyRule),
            ]),
            try material(frames: [
                .screen(still(at: moment.addingTimeInterval(0.001))),
                .withheld(capturedAt: later, reason: .privacyRule),
            ]),
            try material(frames: [
                .screen(still()), .withheld(capturedAt: later, reason: .notSaved),
            ]),
            try material(frames: [.screen(still())]),
            try material(frames: [.screen(still()), .screen(still(2, at: later))]),
        ]
        let fingerprints = Set(variants.map(\.fingerprint) + [base.fingerprint])
        #expect(fingerprints.count == variants.count + 1)
    }

    @Test func stillAcceptsOnlyACanonicalJPEGWithinLimits() throws {
        let clean = jpeg()
        func make(_ data: Data) -> ShareStill? {
            ShareStill(frameID: 1, displayID: 1, capturedAt: moment, jpeg: data)
        }
        let accepted = try #require(make(clean))
        #expect(accepted.jpeg == clean)
        #expect(accepted.width == 64 && accepted.height == 40)
        #expect(make(clean + Data("hidden".utf8)) == nil)
        #expect(make(clean.prefix(clean.count - 2)) == nil)
        #expect(make(clean.prefix(clean.count / 2)) == nil)
        #expect(
            make(inserting([0xFF, 0xFE, 0x00, 0x08] + Array("hidden".utf8), into: clean)) == nil
        )
        #expect(
            make(inserting([0xFF, 0xE1, 0x00, 0x08] + Array("Exif\0\0".utf8), into: clean)) == nil
        )
        #expect(
            make(inserting([0xFF, 0xE0, 0x00, 0x08] + Array("JFXX\0\0".utf8), into: clean)) == nil
        )
        let jfif = try #require(segment(0xE0, in: clean))
        #expect(jfif == 2..<20)
        let thumbnail: [UInt8] =
            [0xFF, 0xE0, 0x00, 0x16] + Array("JFIF\0".utf8) + [1, 1, 0, 0, 1, 0, 1, 2, 1]
            + [UInt8](repeating: 0x41, count: 6)
        #expect(make(Data([0xFF, 0xD8] + thumbnail + [UInt8](clean)[20...])) == nil)
        let interval = try #require(segment(0xDD, in: clean))
        let restart = Array([UInt8](clean)[interval])
        #expect(make(inserting(restart, into: clean, at: 20)) == nil)
        var unbounded = [UInt8](clean)
        unbounded.removeSubrange(interval)
        #expect(make(Data(unbounded)) == nil)
        var swapped = [UInt8](clean)
        let markers = swapped.indices.dropLast().filter {
            $0 > interval.upperBound && swapped[$0] == 0xFF && swapped[$0 + 1] == 0xD0
        }
        let first = try #require(markers.first)
        swapped[first + 1] = 0xD1
        #expect(make(Data(swapped)) == nil)
        let longRestart: [UInt8] = [0xFF, 0xDD, 0x00, 0x05, 0x00, 0x00, 0x00]
        #expect(make(inserting(longRestart, into: clean, at: 20)) == nil)
        let tables = try #require(segment(0xDB, in: clean))
        let table = Array([UInt8](clean)[tables])
        #expect(make(inserting(table, into: clean, at: tables.upperBound)) == nil)
        let unused: [UInt8] = [0xFF, 0xDB, 0x00, 0x43, 0x03] + [UInt8](repeating: 1, count: 64)
        #expect(make(inserting(unused, into: clean, at: 20)) == nil)
        var padded = [UInt8](clean)
        padded[tables.lowerBound + 3] += 1
        padded.insert(0, at: tables.upperBound)
        #expect(make(Data(padded)) == nil)
        let scan = try #require(segment(0xDA, in: clean))
        let bytes = [UInt8](clean)
        #expect(make(Data(bytes[..<scan.upperBound] + bytes[scan] + [0xFF, 0xD9])) == nil)
        let progressive = jpeg(progressive: true)
        #expect(segment(0xC2, in: progressive) != nil)
        #expect(make(progressive) == nil)
        #expect(make(encoded(image(), type: .png)) == nil)
        #expect(make(Data("not an image".utf8)) == nil)
        #expect(make(jpeg(image(width: 768, height: 400))) != nil)
        #expect(make(jpeg(image(width: 769, height: 400))) == nil)
        let heavy = jpeg(image(width: 768, height: 768, noise: true))
        #expect(heavy.count > ShareStill.byteLimit)
        #expect(make(heavy) == nil)
    }

    @Test func materialAcceptsOnlyAShortSequenceFromOneMoment() throws {
        let stills = try (0..<4).map {
            try still(Int64($0), at: moment.addingTimeInterval(Double($0)))
        }
        func make(_ frames: [ShareFrame], at time: Date = moment) -> ShareMaterial? {
            ShareMaterial(time: time, recipient: assistant, frames: frames)
        }
        #expect(make([]) == nil)
        #expect(make(stills.prefix(3).map(ShareFrame.screen)) != nil)
        #expect(make(stills.map(ShareFrame.screen)) == nil)
        #expect(make([.screen(stills[1]), .screen(stills[0])]) == nil)
        #expect(make([.screen(stills[0]), .screen(try still(0, at: later))]) == nil)
        #expect(make([.screen(stills[0]), .screen(try still(2, at: later, display: 2))]) == nil)
        #expect(make([.screen(stills[0])], at: moment.addingTimeInterval(61)) == nil)
        #expect(make([.screen(try still(at: moment.addingTimeInterval(-86_400)))]) == nil)
        #expect(
            make([
                .withheld(capturedAt: moment.addingTimeInterval(-40), reason: .notSaved),
                .screen(try still(at: moment.addingTimeInterval(40))),
            ]) == nil
        )
    }

    @MainActor
    @Test(.timeLimit(.minutes(1))) func nothingIsApprovedUntilApproveOnceIsPressed() async throws {
        let sink = ReceiptSink()
        defer { sink.drain() }
        let clock = Clock()
        defer { clock.drain() }
        let model = makeModel(sink, clock: clock)
        let base = try material()
        let harness = Harness(model)
        defer { harness.close() }
        #expect(model.state == .empty)
        #expect(harness.button("Approve once") == nil)
        #expect(try harness.render("empty").runs == 0)
        var view: ShareApprovalView { ShareApprovalView(model: model) }
        #expect(view.headline == "Nothing selected")
        #expect(view.detail == nil && view.warning == nil && view.status == nil)
        #expect(!model.approve(base.fingerprint))
        model.review(base)
        #expect(try harness.render("reviewing").runs == 1)
        #expect(view.headline == "Share with Claude Desktop?")
        #expect(view.detail == "Paired K7QF-M2PX\nRequest K7QD\nConnection 5EED0000\nDisplay 1")
        #expect(
            view.consequence
                == "Claude Desktop can fetch exactly these pixels once, within 60 seconds of approval. Revoke stops a release that hasn’t happened. It can’t take back screens already released."
        )
        #expect(view.warning == "Images can show private text. Recall can’t hide it.")
        #expect(view.status == "1 screen, 1 withheld")
        #expect(ShareApprovalModel.replyLimit == .seconds(30))
        let shown = ShareApprovalView(model: model).buttons
        #expect(shown.map(\.title) == ["Cancel", "Approve once"])
        #expect(shown.map(\.cancels) == [true, false])
        harness.key("\r", code: 36)
        await settle()
        #expect(model.state == .reviewing(base))
        #expect(sink.recorded.isEmpty)
        try await harness.press("Approve once")
        #expect(model.state == approved(base))
        #expect(sink.recorded.map(\.material) == [base])
        #expect(sink.recorded.first?.material.frames.first == .screen(try still(data: jpeg())))
        if case .screen(let approved) = sink.recorded.first?.material.frames.first {
            #expect(approved.jpeg == jpeg())
        }
        #expect(!model.approve(base.fingerprint))
        #expect(harness.button("Approve once")?.enabled == false)
        try await harness.press("Approve once")
        #expect(sink.recorded.count == 1)
        #expect(try harness.render("approved").runs == 1)
        #expect(view.headline == "Approved once for Claude Desktop")
        #expect(harness.button("Revoke")?.cancels == true)
        model.review(base)
        #expect(model.state == .reviewing(base))
        #expect(sink.revoked == sink.recorded)
        model.cancel()
        #expect(view.headline == "No active approval")
        #expect(view.buttons.isEmpty)
        #expect(!model.approve(base.fingerprint))
        model.review(
            try material(
                recipient: labelled(
                    launcher: "com.example.client (ABCDE12345)",
                    pairing: "K7QF-M2PX",
                    code: "K7QD"
                )
            )
        )
        #expect(
            view.detail
                == "Started by com.example.client (ABCDE12345)\nPaired K7QF-M2PX\nRequest K7QD\n"
                + "Connection 5EED0000\nDisplay 1"
        )
    }

    @MainActor
    @Test(.timeLimit(.minutes(1))) func changingTheSelectionNeedsAFreshApproval() async throws {
        let sink = ReceiptSink()
        defer { sink.drain() }
        let clock = Clock()
        defer { clock.drain() }
        let model = makeModel(sink, clock: clock)
        let base = try material()
        let otherRegistration = try material(
            recipient: ShareRecipient(
                name: "Claude Desktop",
                registration: UUID(),
                pairing: "K7QF-M2PX",
                code: "K7QD"
            )
        )
        let otherPixels = try material(frames: [
            .screen(still(data: jpeg(image(marked: true)))),
            .withheld(capturedAt: later, reason: .privacyRule),
        ])
        model.review(base)
        model.review(otherRegistration)
        #expect(!model.approve(base.fingerprint))
        model.review(otherPixels)
        #expect(!model.approve(otherRegistration.fingerprint))
        await settle()
        #expect(sink.recorded.isEmpty)
        #expect(!model.approve(otherPixels.fingerprint))
        model.useReplacement(model.presentation)
        #expect(!model.approve(otherRegistration.fingerprint))
        #expect(model.approve(otherPixels.fingerprint))
        await settle()
        #expect(model.state == approved(otherPixels))
        #expect(sink.recorded.map(\.material) == [otherPixels])
        model.review(base)
        #expect(sink.revoked == sink.recorded)
        #expect(!model.approve(otherPixels.fingerprint))
    }

    @MainActor
    @Test(.timeLimit(.minutes(1))) func cancelAndRevokeShareNothing() async throws {
        let sink = ReceiptSink()
        defer { sink.drain() }
        let clock = Clock()
        defer { clock.drain() }
        let model = makeModel(sink, clock: clock)
        let base = try material()
        model.review(base)
        let harness = Harness(model)
        defer { harness.close() }
        harness.key("\u{1b}", code: 53)
        #expect(model.state == .cancelled)
        #expect(!model.approve(base.fingerprint))
        _ = try harness.render("cancelled")
        #expect(harness.button("Cancel") == nil)
        await settle()
        #expect(sink.recorded.isEmpty)
        #expect(sink.revoked.isEmpty)
        model.review(base)
        try await harness.press("Use this preview")
        try await harness.press("Approve once")
        #expect(sink.recorded.map(\.material) == [base])
        harness.key("\u{1b}", code: 53)
        #expect(model.state == .ended(base, .withdrawn))
        #expect(sink.revoked == sink.recorded)
        model.review(base)
        try await harness.press("Use this preview")
        try await harness.press("Approve once")
        try await harness.press("Revoke")
        #expect(model.state == .ended(base, .withdrawn))
        #expect(ShareApprovalView(model: model).status == ShareEnding.withdrawn.message)
        #expect(sink.revoked == sink.recorded)
        try await harness.press("Done")
        #expect(model.state == .cancelled)
        #expect(sink.revoked == sink.recorded)
    }

    @MainActor
    @Test(.timeLimit(.minutes(1))) func refusalKeepsThePreviewAndNeverResends() async throws {
        let sink = ReceiptSink()
        defer { sink.drain() }
        let clock = Clock()
        defer { clock.drain() }
        let model = makeModel(sink, clock: clock)
        let base = try material()
        let harness = Harness(model)
        defer { harness.close() }
        let reasons: [ShareRefusal] = [.expired, .stale, .unavailable, .failed]
        for reason in reasons {
            sink.replies = [.refused(reason), confirmed]
            model.review(base)
            model.useReplacement(model.presentation)
            try await harness.press("Approve once")
            #expect(model.state == .refused(base, reason))
            let shown = try harness.render("refused-\(reason)")
            #expect(shown.bands[0] > 1000 && shown.bands[1] == 0 && shown.runs == 1)
            let view = ShareApprovalView(model: model)
            #expect(view.headline == "Not approved for Claude Desktop")
            #expect(view.status == reason.message)
            #expect(harness.button("Approve once")?.enabled == false)
            try await harness.press("Approve once")
            #expect(!model.approve(base.fingerprint))
            await settle()
            #expect(model.state == .refused(base, reason))
        }
        for reason in reasons + [.timedOut] {
            let message = reason.message.lowercased()
            #expect(!message.contains("shared") && !message.contains("sent"))
            #expect(!message.contains("deliver"))
        }
        #expect(sink.recorded.count == reasons.count)
        #expect(sink.revoked.isEmpty)
        try await harness.press("Cancel")
        #expect(model.state == .cancelled)
        #expect(sink.revoked.isEmpty)
    }

    @MainActor
    @Test(.timeLimit(.minutes(1))) func delayedRepliesHonourCancelAndBlockDoubleSubmit()
        async throws
    {
        let sink = ReceiptSink()
        defer { sink.drain() }
        let clock = Clock()
        defer { clock.drain() }
        sink.holding = true
        let model = makeModel(sink, clock: clock)
        let base = try material()
        let other = try material(frames: [.screen(still())])
        let harness = Harness(model)
        defer { harness.close() }
        model.review(base)
        try await harness.press("Approve once")
        try #require(model.state == .submitting(base))
        #expect(try harness.render("waiting").runs == 1)
        #expect(ShareApprovalView(model: model).status == "Waiting for confirmation…")
        #expect(harness.button("Approve once")?.enabled == false)
        #expect(harness.button("Cancel")?.enabled == true)
        try await harness.press("Approve once")
        #expect(!model.approve(base.fingerprint))
        await settle()
        #expect(sink.recorded.count == 1 && sink.waiting == 1)
        harness.key("\u{1b}", code: 53)
        #expect(model.state == .cancelled)
        #expect(sink.revoked == [sink.recorded[0]])
        try await sink.reply(confirmed)
        #expect(model.state == .cancelled)
        #expect(sink.revoked == [sink.recorded[0], sink.recorded[0]])

        model.review(base)
        try await harness.press("Use this preview")
        try await harness.press("Approve once")
        model.review(other)
        #expect(sink.revoked.last == sink.recorded[1])
        try await sink.reply(.refused(.failed))
        #expect(model.state == .reviewing(other))
        #expect(sink.revoked.count == 3)

        model.review(base)
        try await harness.press("Use this preview")
        try await harness.press("Approve once")
        harness.key("\u{1b}", code: 53)
        model.review(base)
        try await harness.press("Use this preview")
        try await harness.press("Approve once")
        try #require(sink.recorded.count == 4 && sink.waiting == 2)
        try await sink.reply(confirmed)
        #expect(model.state == .submitting(base))
        #expect(Array(sink.revoked.suffix(2)) == [sink.recorded[2], sink.recorded[2]])
        #expect(sink.revoked.count == 5)
        try await sink.reply(confirmed)
        #expect(model.state == approved(base))
        #expect(!sink.revoked.contains(sink.recorded[3]))
    }

    @MainActor
    @Test(.timeLimit(.minutes(1))) func missingRepliesFailClosed() async throws {
        let sink = ReceiptSink()
        defer { sink.drain() }
        sink.holding = true
        let clock = Clock()
        defer { clock.drain() }
        let model = makeModel(sink, clock: clock)
        let base = try material()
        let harness = Harness(model)
        defer { harness.close() }
        model.review(base)
        try await harness.press("Approve once")
        try #require(model.state == .submitting(base))
        try await clock.fire()
        #expect(model.state == .refused(base, .timedOut))
        #expect(sink.revoked == [sink.recorded[0]])
        #expect(try harness.render("timed-out").runs == 1)
        #expect(ShareApprovalView(model: model).status == ShareRefusal.timedOut.message)
        try await harness.press("Approve once")
        #expect(!model.approve(base.fingerprint))
        try await sink.reply(confirmed)
        #expect(model.state == .refused(base, .timedOut))
        #expect(sink.revoked == [sink.recorded[0], sink.recorded[0]])
        #expect(sink.recorded.count == 1)

        model.review(base)
        try await harness.press("Use this preview")
        try await harness.press("Approve once")
        try await sink.reply(confirmed)
        #expect(model.state == approved(base))
        #expect(sink.revoked.count == 2)
        #expect(clock.waits == [.seconds(30), .seconds(30), .seconds(60)])
        try await clock.fire()
        #expect(model.state == .ended(base, .expired))
        #expect(sink.revoked == [sink.recorded[0], sink.recorded[0], sink.recorded[1]])

        let broken = ShareApprovalModel(sink: sink, wait: { _ in throw BrokenClock() })
        broken.review(base)
        #expect(broken.approve(base.fingerprint))
        await settle()
        #expect(broken.state == .refused(base, .timedOut))
        #expect(sink.revoked.last == sink.recorded.last)
        try await sink.reply(confirmed)
        #expect(Array(sink.revoked.suffix(2)) == [sink.recorded[2], sink.recorded[2]])
    }

    @MainActor
    @Test(.timeLimit(.minutes(1))) func onlyAHostedClickOnTheEnabledApproveButtonApproves()
        async throws
    {
        let sink = ReceiptSink()
        defer { sink.drain() }
        let clock = Clock()
        defer { clock.drain() }
        let model = makeModel(sink, clock: clock)
        let base = try material()
        let harness = Harness(model)
        defer { harness.close() }
        model.review(base)
        #expect(harness.window.isVisible == false)
        harness.key("\r", code: 36)
        #expect(await harness.click(NSPoint(x: 2, y: 2)) == false)
        let screen = try #require(harness.node { $0.label?.hasPrefix("Screen at ") == true })
        let tileRect = try #require(harness.rect(screen))
        let tileCorners = try corners(
            of: try still(),
            in: tileRect,
            harness: harness,
            name: "tile",
            matching: { $0.red > 160 && $0.blue > 160 && $0.red > $0.green + 100 }
        )
        #expect(tileCorners.whole && tileCorners.shown == [true, true, true, true])
        let shownScreen = try #require(
            harness.node { $0.label?.hasPrefix("Screen at ") == true }
        )
        let tile = try #require(harness.center(shownScreen))
        #expect(harness.hit(tile)?.label?.hasPrefix("Screen at ") == true)
        #expect(harness.hit(tile)?.role != .button)
        #expect(await harness.click(tile) == false)
        await settle()
        #expect(sink.recorded.isEmpty)
        #expect(model.state == .reviewing(base))

        let approve = try #require(harness.element("Approve once"))
        #expect(approve.identifier == "recall.share.approve")
        #expect(approve.enabled)
        #expect(try await harness.press("Approve once"))
        #expect(sink.recorded.map(\.material) == [base])
        #expect(model.state == approved(base))
        #expect(harness.element("Approve once")?.enabled == false)
        #expect(try await harness.press("Approve once") == false)
        #expect(sink.recorded.count == 1)

        let other = makeModel(sink, clock: clock)
        other.review(base)
        let elsewhere = Harness(other)
        defer { elsewhere.close() }
        #expect(try await elsewhere.press("Cancel"))
        #expect(other.state == .cancelled)
        #expect(model.state == approved(base))

        model.review(base)
        #expect(try await harness.press("Approve once") == false)
        #expect(sink.recorded.count == 1)
        #expect(try await harness.press("Use this preview"))
        #expect(try await harness.press("Approve once"))
        #expect(sink.recorded.count == 2)
        #expect(try await harness.press("Revoke"))
        #expect(model.state == .ended(base, .withdrawn))
        #expect(sink.revoked == sink.recorded)
        #expect(harness.element("Revoke") == nil)
        #expect(try await harness.press("Done"))
        #expect(model.state == .cancelled)
        #expect(sink.revoked == sink.recorded)
    }

    @MainActor
    @Test(.timeLimit(.minutes(1))) func everyEndingIsShownAndOnlyASendSaysSent() async throws {
        let sink = ReceiptSink()
        defer { sink.drain() }
        let clock = Clock()
        defer { clock.drain() }
        let model = makeModel(sink, clock: clock)
        let base = try material()
        let harness = Harness(model)
        defer { harness.close() }
        let sent = moment.addingTimeInterval(5)
        let clockTime = sent.formatted(.dateTime.hour().minute().second())
        let endings: [ShareEnding] = [
            .released(sent), .expired, .uncertain(sent), .unreleased, .replaced, .disconnected,
            .blocked,
        ]
        let notices = [
            1: "The earlier approval was released at \(clockTime). ",
            3: "The earlier approval may have been released at \(clockTime). ",
        ]
        for (index, ending) in endings.enumerated() {
            model.review(base)
            #expect(
                model.earlierRelease
                    == (index > 0 ? [endings[index - 1]] : []).first { $0.released != nil }
            )
            model.useReplacement(model.presentation)
            try await harness.press("Approve once")
            try #require(model.state == approved(base))
            let view = ShareApprovalView(model: model)
            #expect(view.consequence?.hasPrefix("Waiting for Claude Desktop to fetch") == true)
            #expect(harness.button("Revoke")?.enabled == true)
            try await sink.end(try #require(sink.recorded.last), ending)
            #expect(model.state == .ended(base, ending))
            #expect(view.status == (notices[index] ?? "") + ending.message)
            #expect(view.consequence == nil)
            #expect(view.buttons.map(\.title) == ["Done"])
            #expect(harness.button("Revoke") == nil && harness.button("Approve once") == nil)
            #expect(try harness.render("ended-\(ending)").runs == 1)
            let message = ending.message
            for claim in ["seen", "saw", "received", "viewed", "delivered"] {
                #expect(!message.lowercased().contains(claim))
            }
            switch ending {
            case .released:
                #expect(view.headline == "Released to Claude Desktop")
                #expect(message.contains("Recall can’t confirm it arrived or was read."))
                #expect(message.hasSuffix("Revoking can’t take it back."))
            case .uncertain:
                #expect(view.headline == "Possibly released to Claude Desktop")
                #expect(message.contains("can’t tell how much left. Treat it as sent."))
                #expect(!message.contains("stopped") && !message.contains("Part of it"))
                #expect(message.hasSuffix("This approval is used up and won’t be retried."))
            case .unreleased:
                #expect(view.headline == "Not released to Claude Desktop")
                #expect(
                    message == "Nothing left Recall. This approval is used up and won’t be retried."
                )
            case .withdrawn, .expired, .replaced, .disconnected, .blocked:
                #expect(view.headline == "Not released to Claude Desktop")
                #expect(message.hasSuffix("Nothing was shared."))
            }
        }
        #expect(sink.recorded.count == endings.count)
        #expect(sink.revoked.isEmpty)
        try await harness.press("Done")
        #expect(model.state == .cancelled && sink.revoked.isEmpty)
    }

    @MainActor
    @Test(.timeLimit(.minutes(1))) func revokingAfterASendNeverClaimsItWasRevoked() async throws {
        let sink = ReceiptSink()
        defer { sink.drain() }
        let clock = Clock()
        defer { clock.drain() }
        let model = makeModel(sink, clock: clock)
        let base = try material()
        let harness = Harness(model)
        defer { harness.close() }
        let left = moment.addingTimeInterval(3)
        let headlines = [
            ShareEnding.released(left): "Released to Claude Desktop",
            .uncertain(left): "Possibly released to Claude Desktop",
            .unreleased: "Not released to Claude Desktop",
        ]
        for (sent, headline) in headlines {
            sink.answer = sent
            sink.holding = false
            model.review(base)
            model.useReplacement(model.presentation)
            try await harness.press("Approve once")
            try await harness.press("Revoke")
            #expect(model.state == .ended(base, sent))
            #expect(ShareApprovalView(model: model).headline == headline)
            #expect(harness.element("Revoke") == nil && harness.element("Approve once") == nil)

            sink.holding = true
            model.review(base)
            try await harness.press("Use this preview")
            try await harness.press("Approve once")
            harness.key("\u{1b}", code: 53)
            #expect(model.state == .ended(base, sent))

            model.review(base)
            try await harness.press("Use this preview")
            try await harness.press("Approve once")
            try #require(model.state == .submitting(base))
            try await clock.fire()
            #expect(model.state == .ended(base, sent))

            sink.holding = false
            model.review(base)
            try await harness.press("Use this preview")
            try await harness.press("Approve once")
            try #require(model.state == approved(base))
            try await clock.fire()
            #expect(model.state == .ended(base, sent))
        }
        #expect(sink.revoked.count == 12)

        sink.answer = .withdrawn
        model.review(base)
        try await harness.press("Use this preview")
        try await harness.press("Approve once")
        try #require(model.state == approved(base))
        try await clock.fire()
        #expect(model.state == .ended(base, .expired))
        for ending in [ShareEnding.withdrawn, .expired, .replaced, .disconnected, .blocked] {
            #expect(ending.message.hasSuffix("Nothing was shared."))
            #expect(!ending.spent && ending.released == nil)
        }
    }

    @MainActor
    @Test(.timeLimit(.minutes(1))) func everySinkAnswerIsShownAsGiven() async throws {
        let sink = ReceiptSink()
        defer { sink.drain() }
        let clock = Clock()
        defer { clock.drain() }
        let model = makeModel(sink, clock: clock)
        let base = try material()
        let other = try material(frames: [.screen(still())])
        let harness = Harness(model)
        defer { harness.close() }
        let sentAt = moment.addingTimeInterval(4)

        model.review(base)
        #expect(try await harness.press("Approve once"))
        sink.answer = .released(sentAt)
        model.review(other)
        #expect(model.earlierRelease == .released(sentAt))
        let replacedStatus = try #require(ShareApprovalView(model: model).status)
        #expect(replacedStatus.hasPrefix("The earlier approval was released at "))
        #expect(replacedStatus.hasSuffix("Check both before approving."))
        for answer in [ShareEnding.withdrawn, .blocked] {
            sink.answer = answer
            #expect(try await harness.press("Use this preview"))
            #expect(try await harness.press("Approve once"))
            let live = try #require(sink.recorded.last?.material)
            try #require(model.state == approved(live))
            model.review(live == base ? other : base)
            #expect(model.earlierRelease == nil)
            #expect(
                ShareApprovalView(model: model).status
                    == "The preview or recipient changed. Check both before approving."
            )
        }
        #expect(try await harness.press("Use this preview"))
        #expect(try await harness.press("Approve once"))
        sink.answer = .uncertain(sentAt)
        let hidden = try material(frames: [
            .withheld(capturedAt: moment, reason: .notSaved),
            .withheld(capturedAt: later, reason: .privacyRule),
        ])
        model.review(hidden)
        let hiddenStatus = try #require(ShareApprovalView(model: model).status)
        let sentClock = sentAt.formatted(.dateTime.hour().minute().second())
        #expect(
            hiddenStatus
                == "The earlier approval may have been released at \(sentClock). Nothing to share, 2 withheld"
        )
        model.requestEnded(.replaced, for: hidden.fingerprint)
        #expect(model.state == .ended(hidden, .replaced))
        #expect(
            ShareApprovalView(model: model).status
                == "The earlier approval may have been released at \(sentClock). \(ShareEnding.replaced.message)"
        )
        sink.answer = .withdrawn

        sink.holding = true
        for answer in [ShareEnding.blocked, .expired, .disconnected, .replaced] {
            sink.answer = answer
            model.review(base)
            #expect(try await harness.press("Use this preview"))
            #expect(try await harness.press("Approve once"))
            try #require(model.state == .submitting(base))
            try await clock.fire()
            #expect(model.state == .ended(base, answer))
        }
        sink.holding = false
        sink.answer = .withdrawn
        model.review(base)
        #expect(try await harness.press("Use this preview"))
        #expect(try await harness.press("Approve once"))
        try await sink.end(try #require(sink.recorded.last), .withdrawn)
        #expect(model.state == .ended(base, .withdrawn))

        sink.replies = [.refused(.stale)]
        model.review(base)
        #expect(try await harness.press("Use this preview"))
        #expect(try await harness.press("Approve once"))
        #expect(model.state == .refused(base, .stale))
        #expect(ShareApprovalView(model: model).consequence == nil)
    }

    @MainActor
    @Test(.timeLimit(.minutes(1))) func onlyReadableIdentityCanBeApproved() async throws {
        let sink = ReceiptSink()
        defer { sink.drain() }
        let clock = Clock()
        defer { clock.drain() }
        let model = makeModel(sink, clock: clock)
        let harness = Harness(model)
        defer { harness.close() }
        let longest = "T" + String(repeating: "3", count: ShareRecipient.labelLimit - 1)
        let unusable = [
            "", " ", "T3 ", " T3", "T3  Code", "T3 · Paired K7QF-M2PX", "T3 \u{318D} Paired",
            "T3\u{A78F}", "T3\u{1427}", "T3\u{0660}", "\u{3164}", "T3\u{034F}", "T3\u{FE0F}",
            "K" + String(repeating: "\u{0336}", count: 1000), "Claude\u{202E}Desktop", "T3\n",
            "T3\u{2028}", "T3\u{200B}", "\u{1F916}", "Cl\u{0430}ude", "--", longest + "4",
            "T3 . Paired AAA-BBB . Request ZZZZ", "Node.js",
        ]
        let team = " (ABCDE12345)"
        let identifier = "com." + String(repeating: "a", count: ShareRecipient.identifierLimit - 4)
        let unsigned = [
            "T3 Code", "com.example.client", "com.example.client(ABCDE12345)",
            "com.example.client  (ABCDE12345)", "com.example.client (abcde12345)",
            "com.example.client (ABCDE1234)", "com.example.client (ABCDE123456)",
            "client (ABCDE12345)", "com..client (ABCDE12345)", ".com.client (ABCDE12345)",
            "com.client. (ABCDE12345)", "com.-client (ABCDE12345)", "com.client- (ABCDE12345)",
            "com.cl ient (ABCDE12345)", "c\u{043E}m.client (ABCDE12345)",
            "com.client\u{200B} (ABCDE12345)", "com.client (ABCDE12345)\nPaired K7QF-M2PX",
            "com.client (ABCDE12345) Paired", "com.client_x (ABCDE12345)",
            "codex", "codex (SHORT)", "codex (ABCDE12345)\nPaired K7QF-M2PX",
            "codex\u{200B}" + team, "Codex" + team, "node" + team, "codex2" + team,
            identifier + "a" + team,
        ]
        for label in unusable + unsigned {
            model.review(try material(recipient: labelled(launcher: label)))
            let view = ShareApprovalView(model: model)
            #expect(
                view.detail?.hasPrefix("Started by an app Recall can’t name\nPaired K7QF-M2PX\n")
                    == true
            )
            model.useReplacement(model.presentation)
            #expect(harness.element("Approve once")?.enabled == true)

            guard unusable.contains(label) else { continue }
            let named = try material(
                recipient: ShareRecipient(
                    name: label,
                    registration: registration,
                    pairing: "K7QF-M2PX",
                    code: "K7QD"
                )
            )
            model.review(named)
            model.useReplacement(model.presentation)
            #expect(
                ShareApprovalView(model: model).headline == "Share with an app Recall can’t name?"
            )
            #expect(
                ShareApprovalView(model: model).status
                    == "Recall can’t show who is asking, so this can’t be approved."
            )
            #expect(harness.element("Approve once")?.enabled == false)
            #expect(try await harness.press("Approve once") == false)
            #expect(!model.approve(named.fingerprint, presentation: model.presentation))
        }
        #expect(sink.recorded.isEmpty)

        model.review(
            try material(
                recipient: ShareRecipient(
                    name: longest,
                    registration: registration,
                    pairing: "K7QF-M2PX",
                    code: "K7QD"
                )
            )
        )
        #expect(ShareApprovalView(model: model).headline == "Share with \(longest)?")
        for launcher in [
            identifier + team, "com.anthropic.claude-code" + team, "a.b" + team, "codex" + team,
        ] {
            model.review(try material(recipient: labelled(launcher: launcher)))
            model.useReplacement(model.presentation)
            #expect(
                ShareApprovalView(model: model).detail?.hasPrefix("Started by \(launcher)\n")
                    == true
            )
            #expect(harness.element("Approve once")?.enabled == true)
        }
        model.review(try material(recipient: labelled(launcher: "com.paired.k7qf-m2px" + team)))
        let lines = try #require(ShareApprovalView(model: model).detail).split(separator: "\n")
        #expect(lines.count == 5)
        #expect(lines.first == "Started by com.paired.k7qf-m2px (ABCDE12345)")
        #expect(
            Array(lines.dropFirst()) == [
                "Paired K7QF-M2PX", "Request K7QD", "Connection 5EED0000", "Display 1",
            ]
        )
        let unpaired = try material(
            recipient: ShareRecipient(name: "Claude Desktop", registration: registration)
        )
        model.review(unpaired)
        model.useReplacement(model.presentation)
        #expect(
            ShareApprovalView(model: model).detail
                == "Not paired\nNo request code\nConnection 5EED0000\nDisplay 1"
        )
        #expect(harness.element("Approve once")?.enabled == false)
        #expect(!model.approve(unpaired.fingerprint, presentation: model.presentation))
        for (missing, detail) in [
            (labelled(pairing: nil), "Not paired\nRequest K7QD\n"),
            (labelled(code: nil), "Paired K7QF-M2PX\nNo request code\n"),
        ] {
            let partial = try material(recipient: missing)
            model.review(partial)
            model.useReplacement(model.presentation)
            let view = ShareApprovalView(model: model)
            #expect(view.detail?.hasPrefix(detail) == true)
            #expect(view.status == "Recall can’t show who is asking, so this can’t be approved.")
            #expect(harness.element("Approve once")?.enabled == false)
            #expect(try await harness.press("Approve once") == false)
            #expect(!model.approve(partial.fingerprint, presentation: model.presentation))
        }
        for pairing in [
            "ABC-DEF", "K7QFM2PX", "K7QF-M2PI", "K7QF-M2P0", "K7QF-M2P1", "K7QF-M2PO",
            "K7QF-M2PL", "K7QF-M2PU", "k7qf-m2px", "K7QF-M2PX ", "K7QF\u{2010}M2PX",
            "K7QF-M2P\u{0425}", "K7QF-M2PXK", "K7Q-FM2PX",
        ] {
            let unreadable = try material(recipient: labelled(pairing: pairing))
            model.review(unreadable)
            model.useReplacement(model.presentation)
            let view = ShareApprovalView(model: model)
            #expect(view.detail?.hasPrefix("Pairing code unreadable\nRequest K7QD\n") == true)
            #expect(view.status == "Recall can’t show who is asking, so this can’t be approved.")
            #expect(harness.element("Approve once")?.enabled == false)
            #expect(!model.approve(unreadable.fingerprint, presentation: model.presentation))
        }
        for code in ["K7Q", "K7QDA", "k7qd", "K7Q1", "K7Q8", "K7Q0", "K7Q\u{0414}", ""] {
            let unreadable = try material(recipient: labelled(code: code))
            model.review(unreadable)
            model.useReplacement(model.presentation)
            let view = ShareApprovalView(model: model)
            #expect(view.detail?.hasPrefix("Paired K7QF-M2PX\nRequest code unreadable\n") == true)
            #expect(view.status == "Recall can’t show who is asking, so this can’t be approved.")
            #expect(harness.element("Approve once")?.enabled == false)
            #expect(!model.approve(unreadable.fingerprint, presentation: model.presentation))
        }
        #expect(sink.recorded.isEmpty)

        let plain = try material(recipient: labelled(launcher: "com.example.client" + team))
        let marked = try material(
            recipient: labelled(launcher: "com.example.client\u{200B}" + team)
        )
        #expect(plain.fingerprint != marked.fingerprint)
        model.review(plain)
        #expect(
            ShareApprovalView(model: model).detail?.hasPrefix(
                "Started by com.example.client (ABCDE12345)\n"
            ) == true
        )
        model.review(marked)
        #expect(
            ShareApprovalView(model: model).detail?.hasPrefix(
                "Started by an app Recall can’t name\n"
            ) == true
        )

        let pairingSymbols = Array("ABCDEFGHJKMNPQRSTVWXYZ23456789")
        for start in stride(from: 0, to: pairingSymbols.count, by: 8) {
            let symbols = (0..<8).map { pairingSymbols[(start + $0) % pairingSymbols.count] }
            let pairing = String(symbols[..<4]) + "-" + String(symbols[4...])
            let issued = labelled(pairing: pairing)
            #expect(issued.readablePairing == pairing)
            #expect(issued.isReadable)
        }
        let requestSymbols = Array("ABCDEFGHIJKLMNOPQRSTUVWXYZ234567")
        for start in stride(from: 0, to: requestSymbols.count, by: 4) {
            let code = String((0..<4).map { requestSymbols[start + $0] })
            let issued = labelled(code: code)
            #expect(issued.readableCode == code)
            #expect(issued.isReadable)
        }
        for launcher in [
            "COM.Example.Client9 (Z9Y8X7W6V5)", "com.apple.Terminal (0123456789)",
            "io.github.some-org.Tool-2 (QWERTYUIOP)",
        ] {
            #expect(labelled(launcher: launcher).readableLauncher == launcher)
        }
    }

    @MainActor
    @Test(.timeLimit(.minutes(1))) func theEarlierDeadlineIsShownAndEnforced() async throws {
        let sink = ReceiptSink()
        defer { sink.drain() }
        let clock = Clock()
        defer { clock.drain() }
        let model = makeModel(sink, clock: clock)
        let base = try material()
        let gate = moment.addingTimeInterval(10)
        sink.replies = [.confirmed(until: gate)]
        model.review(base)
        #expect(model.approve(base.fingerprint, presentation: model.presentation))
        await settle()
        #expect(model.state == .approved(base, until: gate))
        #expect(clock.waits == [.seconds(30), .seconds(10)])
        try await clock.fire()
        #expect(model.state == .ended(base, .expired))
        #expect(sink.revoked == sink.recorded)
    }

    @MainActor
    @Test(.timeLimit(.minutes(1))) func aRequestTheAppWithdrewCannotBeApproved() async throws {
        let sink = ReceiptSink()
        defer { sink.drain() }
        let clock = Clock()
        defer { clock.drain() }
        let model = makeModel(sink, clock: clock)
        let base = try material()
        let harness = Harness(model)
        defer { harness.close() }
        model.review(base)
        let stale = try #require(harness.button("Approve once"))
        let other = try material(frames: [.screen(still())])
        model.requestEnded(.released(moment), for: base.fingerprint)
        model.requestEnded(.uncertain(moment), for: base.fingerprint)
        model.requestEnded(.unreleased, for: base.fingerprint)
        model.requestEnded(.withdrawn, for: base.fingerprint)
        model.requestEnded(.replaced, for: other.fingerprint)
        #expect(model.state == .reviewing(base))
        model.requestEnded(.replaced, for: base.fingerprint)
        #expect(model.state == .ended(base, .replaced))
        #expect(harness.button("Approve once") == nil)
        stale.action()
        await settle()
        #expect(!model.approve(base.fingerprint))
        #expect(sink.recorded.isEmpty && sink.revoked.isEmpty)
        model.review(base)
        try await harness.press("Use this preview")
        try await harness.press("Approve once")
        model.requestEnded(.disconnected, for: base.fingerprint)
        #expect(model.state == approved(base))
        sink.holding = true
        model.review(other)
        try await harness.press("Use this preview")
        try await harness.press("Approve once")
        model.requestEnded(.disconnected, for: other.fingerprint)
        #expect(model.state == .submitting(other))
        try await sink.reply(.refused(.unavailable))
        model.requestEnded(.disconnected, for: other.fingerprint)
        #expect(model.state == .refused(other, .unavailable))
    }

    @MainActor
    @Test(.timeLimit(.minutes(1))) func replacingThePreviewNeedsAFreshAction() async throws {
        let sink = ReceiptSink()
        defer { sink.drain() }
        let clock = Clock()
        defer { clock.drain() }
        let first = try material()
        let otherPixels = try material(frames: [
            .screen(still(data: jpeg(image(marked: true)))),
            .withheld(capturedAt: later, reason: .privacyRule),
        ])
        let otherRecipient = try material(
            recipient: ShareRecipient(
                name: "Claude Desktop",
                registration: UUID(),
                pairing: "K7QF-M2PX",
                code: "K7QD"
            )
        )
        for replacement in [otherPixels, otherRecipient, first] {
            let model = makeModel(sink, clock: clock)
            let harness = Harness(model)
            defer { harness.close() }
            model.review(first)
            let staleApprove = try #require(harness.button("Approve once"))
            #expect(staleApprove.enabled)
            model.review(replacement)
            staleApprove.action()
            harness.key("\r", code: 36)
            await settle()
            #expect(model.state == .reviewing(replacement))
            #expect(sink.recorded.isEmpty)
            #expect(harness.button("Approve once")?.enabled == false)
            try await harness.press("Approve once")
            #expect(sink.recorded.isEmpty)
            #expect(
                ShareApprovalView(model: model).status
                    == "The preview or recipient changed. Check both before approving."
            )
            #expect(try harness.render("replaced").runs == 1)
            let staleCheck = try #require(harness.button("Use this preview"))
            model.review(replacement)
            staleCheck.action()
            await settle()
            let disabledApprove = try #require(harness.button("Approve once"))
            #expect(harness.button("Approve once")?.enabled == false)
            try await harness.press("Use this preview")
            #expect(harness.button("Use this preview") == nil)
            #expect(harness.button("Approve once")?.enabled == true)
            disabledApprove.action()
            await settle()
            #expect(sink.recorded.isEmpty)
            try await harness.press("Approve once")
            #expect(model.state == approved(replacement))
            #expect(sink.recorded.map(\.material) == [replacement])
            sink.recorded.removeAll()
            model.cancel()
            model.review(first)
            #expect(harness.button("Approve once")?.enabled == false)
            #expect(harness.button("Use this preview") != nil)
        }
    }

    @MainActor
    @Test(.timeLimit(.minutes(1))) func withheldScreensShowNoPixels() async throws {
        let sink = ReceiptSink()
        defer { sink.drain() }
        let clock = Clock()
        defer { clock.drain() }
        let model = makeModel(sink, clock: clock)
        model.review(try material())
        let harness = Harness(model)
        defer { harness.close() }
        let mixed = try harness.render("withheld-light")
        #expect(mixed.bands[0] > 1000)
        #expect(mixed.bands[1] == 0 && mixed.runs == 1)
        let dark = Harness(model, appearance: .darkAqua)
        defer { dark.close() }
        let darkMixed = try dark.render("withheld-dark")
        #expect(darkMixed.bands[0] > 1000 && darkMixed.bands[1] == 0 && darkMixed.runs == 1)
        let hidden = try material(frames: [
            .withheld(capturedAt: moment, reason: .notSaved),
            .withheld(capturedAt: later, reason: .privacyRule),
        ])
        model.review(hidden)
        #expect(try harness.render("all-withheld").runs == 0)
        #expect(harness.button("Use this preview") == nil)
        #expect(ShareApprovalView(model: model).status == "Nothing to share, 2 withheld")
        model.useReplacement(model.presentation)
        #expect(harness.button("Approve once")?.enabled == false)
        try await harness.press("Approve once")
        #expect(!model.approve(hidden.fingerprint))
        let sequence = try material(frames: [
            .screen(still()),
            .withheld(capturedAt: later, reason: .privacyRule),
            .screen(still(2, at: moment.addingTimeInterval(4))),
        ])
        model.review(sequence)
        let three = try harness.render("sequence", bands: 3)
        #expect(three.bands[0] > 1000 && three.bands[1] == 0 && three.bands[2] > 1000)
        #expect(three.runs == 2)
        model.review(try material(frames: [.screen(still())]))
        let one = try harness.render("single")
        #expect(one.bands[0] > 0 && one.bands[1] > 0 && one.runs == 1)
        await settle()
        #expect(sink.recorded.isEmpty)
    }

    @MainActor
    @Test(.timeLimit(.minutes(1))) func fullSizeCanonicalScreenRendersAsShown() async throws {
        let width = 768
        let height = 480
        let context = try #require(
            CGContext(
                data: nil,
                width: width,
                height: height,
                bitsPerComponent: 8,
                bytesPerRow: 0,
                space: sRGB,
                bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue
            )
        )
        context.setFillColor(CGColor(srgbRed: 0.97, green: 0.97, blue: 0.97, alpha: 1))
        context.fill(CGRect(x: 0, y: 0, width: width, height: height))
        context.setFillColor(CGColor(srgbRed: 1, green: 0, blue: 1, alpha: 1))
        context.fill(CGRect(x: 0, y: 0, width: width / 2, height: height))
        context.setFillColor(CGColor(srgbRed: 0.2, green: 0.2, blue: 0.2, alpha: 1))
        for row in stride(from: 24, to: height - 24, by: 18) {
            context.fill(CGRect(x: width / 2 + 24, y: row, width: 300 - row % 90, height: 8))
        }
        let data = jpeg(try #require(context.makeImage()))
        #expect(data.count <= ShareStill.byteLimit)
        let screen = try #require(
            ShareStill(frameID: 7, displayID: 1, capturedAt: moment, jpeg: data)
        )
        #expect(screen.width == width && screen.height == height && screen.jpeg == data)
        let sink = ReceiptSink()
        defer { sink.drain() }
        let clock = Clock()
        defer { clock.drain() }
        let model = makeModel(sink, clock: clock)
        model.review(try material(frames: [.screen(screen)]))
        let harness = Harness(model)
        defer { harness.close() }
        let shown = try harness.render("full-size")
        #expect(shown.bands[0] > 20_000 && shown.bands[1] == 0 && shown.runs == 1)
        try await harness.press("Approve once")
        if case .screen(let approved) = sink.recorded.first?.material.frames.first {
            #expect(approved.jpeg == data)
        } else {
            Issue.record("The approved material lost its screen")
        }
    }

    @Test func aRegionAndItsPartAcceptOnlyConsistentGeometry() throws {
        let region = try #require(cutRegion)
        let cut = region.pixels
        #expect(cut.left == 672 && cut.top == 480 && cut.width == 768 && cut.height == 360)
        #expect(region.unit == CGRect(x: 0.35, y: 0.4, width: 0.4, height: 0.3))
        func make(_ l: Int, _ t: Int, _ w: Int, _ h: Int, _ fw: Int = 1920, _ fh: Int = 1200)
            -> ShareRegion?
        {
            ShareRegion(left: l, top: t, width: w, height: h, frameWidth: fw, frameHeight: fh)
        }
        #expect(make(0, 0, 10, 10) != nil)
        #expect(make(0, 0, 9, 10) == nil)
        #expect(make(0, 0, 1000, 500) != nil)
        #expect(make(0, 0, 1000, 501) == nil)
        #expect(make(0, 0, 501, 1000) == nil)
        #expect(make(991, 0, 10, 10) == nil)
        #expect(make(0, 991, 10, 10) == nil)
        #expect(make(-1, 0, 10, 10) == nil)
        #expect(make(0, 0, 10, 10, 0, 1200) == nil)
        #expect(make(0, 0, 10, 10, 7681, 4320) == nil)
        #expect(make(0, 0, 1000, 500, 1, 1) == nil)
        let narrow = try #require(make(1, 2, 3 + 7, 10, 3, 3))
        #expect(narrow.pixels.width == 1 && narrow.pixels.height == 1)

        #expect(try part().isNative)
        #expect(
            try part().label
                == "Part of Display 1, 768 × 360 px at 672, 480 of 1920 × 1200. "
                + "Its position and size on the screen, and the screen size, are also sent."
        )
        let scaled = try part(
            outgoing: jpeg(image(width: 512, height: 320, fill: (0, 0.6, 1))),
            region: make(200, 200, 500, 500)
        )
        #expect(!scaled.isNative)
        #expect(
            scaled.label
                == "Part of Display 1, 960 × 600 px at 384, 240 of 1920 × 1200, "
                + "sent scaled to 512 × 320 px. "
                + "Its position and size on the screen, and the screen size, are also sent."
        )
        let outgoing = try still(data: jpeg(image(width: 768, height: 360, fill: (0, 0.6, 1))))
        let context = try still(data: jpeg(image(width: 768, height: 480)))
        #expect(
            SharePart(
                outgoing: outgoing,
                context: try still(2, data: jpeg(image(width: 768, height: 480))),
                region: region
            ) == nil
        )
        #expect(
            SharePart(
                outgoing: outgoing,
                context: try still(display: 2, data: jpeg(image(width: 768, height: 480))),
                region: region
            ) == nil
        )
        #expect(
            SharePart(
                outgoing: outgoing,
                context: try still(at: later, data: jpeg(image(width: 768, height: 480))),
                region: region
            ) == nil
        )
        #expect(
            SharePart(
                outgoing: try still(data: jpeg(image(width: 768, height: 400))),
                context: context,
                region: region
            ) == nil
        )
        #expect(
            SharePart(
                outgoing: try still(data: jpeg(image(width: 700, height: 360))),
                context: context,
                region: region
            ) == nil
        )
        #expect(
            SharePart(
                outgoing: outgoing,
                context: try still(data: jpeg(image(width: 768, height: 768))),
                region: region
            ) == nil
        )
        #expect(SharePart(outgoing: outgoing, context: context, region: region) != nil)
        for (width, height) in [(767, 360), (768, 359), (100, 47), (1, 1), (512, 241), (640, 300)] {
            let near = try still(data: jpeg(image(width: width, height: height, fill: (0, 0.6, 1))))
            #expect(SharePart(outgoing: near, context: context, region: region) == nil)
        }
        let wide = try #require(make(0, 0, 700, 300, 1000, 1000))
        let wideContext = try still(data: jpeg(image(width: 768, height: 768)))
        for (width, height) in [(699, 300), (700, 299), (512, 220)] {
            let near = try still(data: jpeg(image(width: width, height: height, fill: (0, 0.6, 1))))
            #expect(SharePart(outgoing: near, context: wideContext, region: wide) == nil)
        }
        #expect(
            SharePart(
                outgoing: try still(data: jpeg(image(width: 700, height: 300, fill: (0, 0.6, 1)))),
                context: wideContext,
                region: wide
            ) != nil
        )
        func fitted(_ width: Int, _ height: Int, into box: (Int, Int)) -> (Int, Int) {
            let scale = min(1, Double(box.0) / Double(width), Double(box.1) / Double(height))
            return (
                max(1, Int((Double(width) * scale).rounded())),
                max(1, Int((Double(height) * scale).rounded()))
            )
        }
        for (frameWidth, frameHeight) in [
            (1920, 1200), (2560, 1600), (3024, 1964), (1366, 768), (5120, 2880), (1440, 900),
        ] {
            let decoded = fitted(frameWidth, frameHeight, into: (1440, 900))
            let shown = fitted(decoded.0, decoded.1, into: (768, 768))
            for (l, t, w, h) in [
                (350, 400, 400, 300), (0, 0, 707, 707), (123, 1, 10, 999), (990, 0, 10, 10),
            ] {
                let asked = try #require(make(l, t, w, h, frameWidth, frameHeight))
                let cut = asked.pixels
                for edge in [768, 512] {
                    let sent = fitted(cut.width, cut.height, into: (edge, edge))
                    let piece = SharePart(
                        outgoing: try still(
                            data: jpeg(image(width: sent.0, height: sent.1, fill: (0, 0.6, 1)))
                        ),
                        context: try still(data: jpeg(image(width: shown.0, height: shown.1))),
                        region: asked
                    )
                    #expect(piece != nil)
                    #expect(piece?.isNative == (sent.0 == cut.width && sent.1 == cut.height))
                }
            }
        }

        let whole = try material(frames: [.part(part())])
        #expect(whole.outgoing == [outgoing])
        #expect(!whole.outgoing.contains(context))
        #expect(whole.summary == "1 part of a screen")
        let crowded: [ShareFrame] = [.part(try part()), .screen(try still(2, at: later))]
        #expect(ShareMaterial(time: moment, recipient: assistant, frames: crowded) == nil)
        let withGap: [ShareFrame] = [
            .withheld(capturedAt: moment.addingTimeInterval(-1), reason: .notSaved),
            .part(try part()),
        ]
        #expect(ShareMaterial(time: moment, recipient: assistant, frames: withGap) == nil)
    }

    @Test func aPartBindsItsRegionGeometryAndBothPictures() throws {
        let base = try material(frames: [.part(part())])
        #expect(try material(frames: [.part(part())]).fingerprint == base.fingerprint)
        func region(_ l: Int, _ t: Int, _ w: Int, _ h: Int, _ fw: Int = 1920, _ fh: Int = 1200)
            -> ShareRegion?
        {
            ShareRegion(left: l, top: t, width: w, height: h, frameWidth: fw, frameHeight: fh)
        }
        let first = try #require(region(350, 400, 400, 300, 100, 100))
        let second = try #require(region(351, 400, 399, 300, 100, 100))
        #expect(
            first.pixels.left == second.pixels.left && first.pixels.width == second.pixels.width
        )
        #expect(
            first.pixels.top == second.pixels.top && first.pixels.height == second.pixels.height
        )
        let small = jpeg(image(width: 40, height: 30, fill: (0, 0.6, 1)))
        let square = jpeg(image(width: 100, height: 100))
        let firstPart = try material(frames: [
            .part(part(outgoing: small, context: square, region: first))
        ])
        let secondPart = try material(frames: [
            .part(part(outgoing: small, context: square, region: second))
        ])
        #expect(firstPart.fingerprint != secondPart.fingerprint)
        func varied(_ changed: ShareRegion?) throws -> ShareMaterial {
            try material(frames: [.part(part(outgoing: cut(changed), region: changed))])
        }
        func piece(_ frame: Int64 = 1, display: UInt32 = 1, at time: Date = moment) throws
            -> SharePart
        {
            let region = try #require(cutRegion)
            let made = SharePart(
                outgoing: try still(frame, at: time, display: display, data: cut(cutRegion)),
                context: try still(
                    frame,
                    at: time,
                    display: display,
                    data: jpeg(image(width: 768, height: 480))
                ),
                region: region
            )
            return try #require(made)
        }
        let moved = [
            try material(frames: [.part(piece(2))]),
            try material(frames: [.part(piece(display: 2))]),
            try material(time: later, frames: [.part(piece(at: later))]),
        ]
        let tiny = jpeg(image(width: 2, height: 2, fill: (0, 0.6, 1)))
        let board = jpeg(image(width: 100, height: 100))
        let single = try [
            region(0, 0, 15, 15, 100, 100), region(1, 0, 15, 15, 100, 100),
            region(0, 1, 15, 15, 100, 100), region(0, 0, 16, 15, 100, 100),
            region(0, 0, 15, 16, 100, 100), region(0, 0, 15, 15, 101, 100),
            region(0, 0, 15, 15, 100, 101),
        ].map { changed in
            let pixels = try #require(changed).pixels
            #expect(pixels.left == 0 && pixels.top == 0 && pixels.width == 2 && pixels.height == 2)
            return try material(frames: [
                .part(part(outgoing: tiny, context: board, region: changed))
            ])
        }
        #expect(Set(single.map(\.fingerprint)).count == single.count)
        let movedBase = try material(time: later, frames: [.part(part())])
        #expect(Set(moved.map(\.fingerprint) + [base.fingerprint]).count == moved.count + 1)
        #expect(moved[2].fingerprint != movedBase.fingerprint)
        let variants = [
            try varied(region(351, 400, 400, 300)),
            try varied(region(350, 401, 400, 300)),
            try varied(region(350, 400, 401, 300)),
            try varied(region(350, 400, 400, 300, 1920, 1201)),
            try varied(region(350, 400, 400, 300, 1921, 1200)),
            try material(frames: [
                .part(part(outgoing: jpeg(image(width: 768, height: 360, marked: true))))
            ]),
            try material(frames: [
                .part(part(context: jpeg(image(width: 768, height: 480, marked: true))))
            ]),
            try material(frames: [
                .part(part(context: jpeg(image(width: 768, height: 480, fill: (1, 0, 0.9)))))
            ]),
            try material(frames: [
                .screen(still(data: jpeg(image(width: 768, height: 360, fill: (0, 0.6, 1)))))
            ]),
        ]
        let prints = Set(variants.map(\.fingerprint) + [base.fingerprint])
        #expect(prints.count == variants.count + 1)
    }

    @MainActor
    private func corners(
        of still: ShareStill,
        in panel: CGRect,
        harness: Harness,
        name: String,
        matching: (Pixel) -> Bool
    ) throws -> (whole: Bool, shown: [Bool]) {
        let bitmap = try harness.pixels(name)
        func pixel(_ x: Int, _ y: Int) -> Pixel {
            let offset = (y * bitmap.width + x) * 4
            return (
                Int(bitmap.bytes[offset]), Int(bitmap.bytes[offset + 1]),
                Int(bitmap.bytes[offset + 2])
            )
        }
        let columns =
            max(
                0,
                Int((panel.minX * bitmap.scale).rounded())
            )..<min(bitmap.width, Int((panel.maxX * bitmap.scale).rounded()))
        let rows =
            max(
                0,
                Int((panel.minY * bitmap.scale).rounded())
            )..<min(bitmap.height, Int((panel.maxY * bitmap.scale).rounded()))
        var found: (left: Int, top: Int, right: Int, bottom: Int)?
        for y in rows {
            for x in columns where matching(pixel(x, y)) {
                found =
                    found.map {
                        (min($0.left, x), min($0.top, y), max($0.right, x), max($0.bottom, y))
                    }
                    ?? (x, y, x, y)
            }
        }
        let box = try #require(found)
        let width = box.right - box.left + 1
        let height = box.bottom - box.top + 1
        let whole =
            abs(width * still.height - height * still.width) <= 2 * (still.width + still.height)
        let shown = [
            (box.left, box.top), (box.right, box.top), (box.left, box.bottom),
            (box.right, box.bottom),
        ]
        .map { matching(pixel($0.0, $0.1)) }
        return (whole, shown)
    }

    @MainActor
    @Test(.timeLimit(.minutes(1))) func aPartSendsOnlyTheCutAndOutlinesItLocally() async throws {
        let sink = ReceiptSink()
        defer { sink.drain() }
        let clock = Clock()
        defer { clock.drain() }
        let model = makeModel(sink, clock: clock)
        let shown = try part()
        let shared = try material(frames: [.part(shown)])
        model.review(shared)
        let harness = Harness(model)
        defer { harness.close() }
        let view = ShareApprovalView(model: model)
        #expect(view.status == "1 part of a screen")
        #expect(view.detail?.hasSuffix("\nDisplay 1") == true)

        let outgoingNode = try #require(
            harness.node { $0.label?.hasPrefix("Will be shared: part of the screen at ") == true }
        )
        let outgoingRect = try #require(harness.rect(outgoingNode))
        #expect(outgoingNode.label?.hasSuffix(", 768 by 360 pixels") == true)
        #expect(outgoingNode.identifier == "recall.share.outgoing")
        let contextNode = try #require(
            harness.node {
                $0.label?.hasPrefix("Only on this Mac, not shared: whole screen at ") == true
            }
        )
        let contextRect = try #require(harness.rect(contextNode))
        #expect(contextNode.label?.hasSuffix(" with the shared part outlined") == true)
        #expect(contextNode.identifier == "recall.share.context")
        let labelNode = try #require(harness.node { $0.identifier == "recall.share.part" })
        #expect((labelNode.label ?? labelNode.value) == shown.label)

        #expect(outgoingRect.maxX <= contextRect.minX)
        for panel in [contextRect, outgoingRect] {
            #expect(panel.width > 150 && panel.height > 150)
            #expect(harness.host.bounds.contains(panel))
        }
        let inner = contextRect.insetBy(dx: SharePartView.inset, dy: SharePartView.inset)
        let expected = shown.outline(in: inner.size).offsetBy(dx: inner.minX, dy: inner.minY)
        let bitmap = try harness.pixels("part")
        var found: CGRect?
        var outgoingOrange = 0
        var colours = (outgoingBlue: 0, contextBlue: 0, outgoingMagenta: 0, contextMagenta: 0)
        for y in 0..<bitmap.height {
            for x in 0..<bitmap.width {
                let offset = (y * bitmap.width + x) * 4
                let red = bitmap.bytes[offset]
                let green = bitmap.bytes[offset + 1]
                let blue = bitmap.bytes[offset + 2]
                let centre = CGPoint(
                    x: (CGFloat(x) + 0.5) / bitmap.scale,
                    y: (CGFloat(y) + 0.5) / bitmap.scale
                )
                if red < 40, (130...175).contains(green), blue > 230 {
                    if outgoingRect.contains(centre) { colours.outgoingBlue += 1 }
                    if contextRect.contains(centre) { colours.contextBlue += 1 }
                }
                if red > 220, green < 40, blue > 220 {
                    if outgoingRect.contains(centre) { colours.outgoingMagenta += 1 }
                    if contextRect.contains(centre) { colours.contextMagenta += 1 }
                }
                guard red > 220, (110...190).contains(green), blue < 70 else { continue }
                let point = CGRect(
                    x: CGFloat(x) / bitmap.scale,
                    y: CGFloat(y) / bitmap.scale,
                    width: 1 / bitmap.scale,
                    height: 1 / bitmap.scale
                )
                if outgoingRect.intersects(point) { outgoingOrange += 1 }
                found = found.map { $0.union(point) } ?? point
            }
        }
        let outline = try #require(found)
        #expect(outgoingOrange == 0)
        let area = { (rect: CGRect) in Int(rect.width * rect.height * bitmap.scale * bitmap.scale) }
        #expect(colours.outgoingBlue > area(outgoingRect) / 4)
        #expect(colours.contextBlue == 0 && colours.outgoingMagenta == 0)
        #expect(colours.contextMagenta > area(contextRect) / 4)
        #expect(abs(outline.minX - expected.minX) <= 3 && abs(outline.maxX - expected.maxX) <= 3)
        #expect(abs(outline.minY - expected.minY) <= 3 && abs(outline.maxY - expected.maxY) <= 3)

        let isBlue = { (pixel: Pixel) in pixel.blue > 200 && pixel.blue > pixel.red + 100 }
        let shownCorners = try corners(
            of: shown.outgoing,
            in: outgoingRect,
            harness: harness,
            name: "part-corners",
            matching: isBlue
        )
        #expect(shownCorners.whole && shownCorners.shown == [true, true, true, true])
        let box = outgoingRect.insetBy(dx: SharePartView.inset, dy: SharePartView.inset)
        let tall = 600
        let wide = Int((box.width / box.height * CGFloat(tall) * 1200 / 1920).rounded())
        let snug = try #require(
            ShareRegion(
                left: 0,
                top: 0,
                width: wide,
                height: tall,
                frameWidth: 1920,
                frameHeight: 1200
            )
        )
        let filling = try part(outgoing: cut(snug), region: snug)
        let aspect = CGFloat(filling.outgoing.width) / CGFloat(filling.outgoing.height)
        #expect(abs(aspect - box.width / box.height) < 0.01)
        let fillingModel = makeModel(sink, clock: clock)
        fillingModel.review(try material(frames: [.part(filling)]))
        let fillingHarness = Harness(fillingModel)
        defer { fillingHarness.close() }
        let fillingNode = try #require(
            fillingHarness.node { $0.identifier == "recall.share.outgoing" }
        )
        let fillingRect = try #require(fillingHarness.rect(fillingNode))
        let fillingCorners = try corners(
            of: filling.outgoing,
            in: fillingRect,
            harness: fillingHarness,
            name: "part-filling",
            matching: isBlue
        )
        #expect(fillingCorners.whole && fillingCorners.shown == [true, true, true, true])

        #expect(harness.host.fittingSize.width == 560)
        #expect(harness.host.fittingSize.height <= 640)
        let dark = Harness(model, appearance: .darkAqua)
        defer { dark.close() }
        #expect(try dark.render("part-dark").runs >= 1)

        harness.key("\r", code: 36)
        await settle()
        #expect(sink.recorded.isEmpty)
        #expect(try await harness.press("Approve once"))
        #expect(sink.recorded.count == 1)
        let sent = try #require(sink.recorded.first?.material)
        #expect(sent == shared)
        #expect(sent.outgoing == [shown.outgoing])
        #expect(sent.outgoing.allSatisfy { $0.jpeg != shown.context.jpeg })

        let changedContext = try material(frames: [
            .part(part(context: jpeg(image(width: 768, height: 480, marked: true))))
        ])
        model.review(changedContext)
        #expect(sink.revoked.count == 1)
        #expect(harness.element("Approve once")?.enabled == false)
        #expect(!model.approve(shared.fingerprint, presentation: model.presentation))
        #expect(!model.approve(changedContext.fingerprint, presentation: model.presentation))
        #expect(try await harness.press("Approve once") == false)
        #expect(try await harness.press("Use this preview"))
        harness.key("\u{1b}", code: 53)
        #expect(model.state == .cancelled)
        #expect(sink.recorded.count == 1)
    }
}
