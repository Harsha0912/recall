import AppKit
import CoreMedia
import CoreVideo
import Foundation
import ObjectiveC
import RecallCore
import ScreenCaptureKit

@testable import RecallScreen
@testable import RecallStorage

struct PopUp: Sendable {
    var at: Double
    var life: Double
    var small: Bool
}

enum BrowsePlan {
    static let browserID = "test.example.browser"
    static let lead = 6.0
    static let pageEvery = 17.0

    static func life(_ share: Double) -> Double {
        switch share {
        case ..<0.19: 0.3 + share / 0.19 * 0.7
        case ..<0.37: 1 + (share - 0.19) / 0.18
        case ..<0.56: 2 + (share - 0.37) / 0.19 * 2
        default: 4 + (share - 0.56) / 0.44 * 11
        }
    }

    static func popUps(seconds: Int, seed: UInt64 = 11) -> [PopUp] {
        var random = Seeded(state: seed)
        let count = max(1, seconds / 10)
        let lives = (0..<count).map { life((Double($0) + 0.5) / Double(count)) }
            .shuffled(using: &random)
        return lives.enumerated().map { index, life in
            PopUp(
                at: Double(index) * 10 + Double.random(in: 0..<7, using: &random),
                life: life,
                small: index % 5 < 2
            )
        }
    }
}

enum Marker {
    static let enough = 20

    static func count(in buffer: CVPixelBuffer) -> Int? {
        guard CVPixelBufferGetPixelFormatType(buffer) == PixelFormat.screen else { return nil }
        CVPixelBufferLockBaseAddress(buffer, .readOnly)
        defer { CVPixelBufferUnlockBaseAddress(buffer, .readOnly) }
        guard let base = CVPixelBufferGetBaseAddressOfPlane(buffer, 1) else { return nil }
        let width = CVPixelBufferGetWidthOfPlane(buffer, 1)
        let height = CVPixelBufferGetHeightOfPlane(buffer, 1)
        let stride = CVPixelBufferGetBytesPerRowOfPlane(buffer, 1)
        var found = 0
        for y in 0..<height {
            let row = (base + y * stride).assumingMemoryBound(to: UInt8.self)
            for x in 0..<width where row[2 * x] > 175 && row[2 * x + 1] > 195 { found += 1 }
        }
        return found
    }

    static func sample(marked: Bool) -> CVPixelBuffer? {
        var made: CVPixelBuffer?
        CVPixelBufferCreate(nil, 640, 400, PixelFormat.screen, nil, &made)
        guard let made else { return nil }
        CVPixelBufferLockBaseAddress(made, [])
        defer { CVPixelBufferUnlockBaseAddress(made, []) }
        guard let base = CVPixelBufferGetBaseAddressOfPlane(made, 1) else { return nil }
        let stride = CVPixelBufferGetBytesPerRowOfPlane(made, 1)
        for y in 0..<200 {
            let row = (base + y * stride).assumingMemoryBound(to: UInt8.self)
            for x in 0..<320 {
                let inside = marked && (100..<110).contains(x) && (50..<60).contains(y)
                row[2 * x] = inside ? 214 : 128
                row[2 * x + 1] = inside ? 230 : 128
            }
        }
        return made
    }
}

final class SlowFilter: @unchecked Sendable {
    static let shared = SlowFilter()
    typealias Answer = @convention(block) (NSError?) -> Void
    typealias Original =
        @convention(c) (AnyObject, Selector, AnyObject, @escaping Answer) -> Void

    private let lock = NSLock()
    private let queue = DispatchQueue(label: "slow-filter", attributes: .concurrent)
    private var total: [Double] = []
    private var system: [Double] = []
    private var asked = 0
    private var failed = 0

    var seen: (asked: Int, failed: Int, total: [Double], system: [Double]) {
        lock.withLock { (asked: asked, failed: failed, total: total, system: system) }
    }

    func install(seconds: Double, early: Bool) -> Bool {
        let selector = NSSelectorFromString("updateContentFilter:completionHandler:")
        guard let method = class_getInstanceMethod(SCStream.self, selector) else { return false }
        nonisolated(unsafe) let original = unsafeBitCast(
            method_getImplementation(method), to: Original.self
        )
        let headStart = early || seconds <= 0 ? 0 : max(0, seconds - 0.3)
        let replacement: @convention(block) (AnyObject, AnyObject, AnyObject?) -> Void = {
            stream, filter, handler in
            nonisolated(unsafe) let stream = stream
            nonisolated(unsafe) let filter = filter
            nonisolated(unsafe) let kept = (handler as? NSObject).map { $0.copy() as AnyObject }
            let began = Date()
            self.lock.withLock { self.asked += 1 }
            self.queue.asyncAfter(deadline: .now() + headStart) {
                let sent = Date()
                original(stream, selector, filter) { error in
                    let took = Date().timeIntervalSince(sent)
                    nonisolated(unsafe) let error = error
                    let left = max(0, seconds - Date().timeIntervalSince(began))
                    self.queue.asyncAfter(deadline: .now() + left) {
                        self.lock.withLock {
                            self.system.append(took)
                            self.total.append(Date().timeIntervalSince(began))
                            if error != nil { self.failed += 1 }
                        }
                        if let kept { unsafeBitCast(kept, to: Answer.self)(error) }
                    }
                }
            }
        }
        method_setImplementation(
            method, imp_implementationWithBlock(unsafeBitCast(replacement, to: AnyObject.self))
        )
        return true
    }
}

final class PopUpWatch: @unchecked Sendable {
    private let lock = NSLock()
    private let popUps: [PopUp]
    private let start: Date
    private var pictures = 0
    private var whileOpen = 0
    private var unsearched = 0
    private var marked: [(at: Double, samples: Int)] = []
    private var faint = 0

    init(popUps: [PopUp], start: Date) {
        self.popUps = popUps
        self.start = start
    }

    var seen:
        (
            pictures: Int, whileOpen: Int, unsearched: Int, marked: [(at: Double, samples: Int)],
            faint: Int
        )
    {
        lock.withLock {
            (
                pictures: pictures, whileOpen: whileOpen, unsearched: unsearched, marked: marked,
                faint: faint
            )
        }
    }

    func isOpen(at time: Double) -> Bool {
        popUps.contains { time >= $0.at && time <= $0.at + $0.life }
    }

    func look(_ frame: ScreenFrame) {
        let found = Marker.count(in: frame.pixelBuffer)
        let at = frame.capturedAt.timeIntervalSince(start)
        lock.withLock {
            pictures += 1
            if isOpen(at: at) { whileOpen += 1 }
            guard let found else {
                unsearched += 1
                return
            }
            if found >= Marker.enough {
                marked.append((at: at, samples: found))
            } else if found > 0 {
                faint += 1
            }
        }
    }
}

final class WatchedSource: FrameSource, @unchecked Sendable {
    private let source: ScreenCaptureFrameSource
    private let watch: PopUpWatch

    init(_ source: ScreenCaptureFrameSource, watch: PopUpWatch) {
        self.source = source
        self.watch = watch
    }

    func start(
        settings: FrameSourceSettings,
        onFrame: @escaping @Sendable (ScreenFrame) -> Void,
        onStop: @escaping @Sendable (String) -> Void
    ) async throws {
        let watch = watch
        try await source.start(
            settings: settings,
            onFrame: { frame in
                watch.look(frame)
                onFrame(frame)
            },
            onStop: onStop
        )
    }

    func stop() async { await source.stop() }

    func leftOutNote() async -> String? { await source.leftOutNote() }

    func steadyCounts() async -> SteadyCounts? { await source.steadyCounts() }
}

enum BrowseRuns {
    static func check() -> Bool {
        var good = true
        for seconds in [120, 300, 600] {
            let popUps = BrowsePlan.popUps(seconds: seconds)
            let brief = popUps.count { $0.life < 4 }
            let perMinute = Double(popUps.count) * 60 / Double(seconds)
            say(
                "browsecheck \(seconds)s: \(popUps.count) pop-ups, \(f(perMinute)) a minute, "
                    + "\(brief) under 4 s, lives \(f(popUps.map(\.life).min() ?? 0)) to "
                    + "\(f(popUps.map(\.life).max() ?? 0)) s"
            )
            let fits = popUps.allSatisfy { $0.life >= 0.3 && $0.life <= 15 }
            if !fits || brief * 2 <= popUps.count || abs(perMinute - 6) > 0.5 { good = false }
        }
        let with = Marker.sample(marked: true).flatMap(Marker.count)
        let without = Marker.sample(marked: false).flatMap(Marker.count)
        if with != 100 || without != 0 { good = false }
        say(
            "browsecheck marker: made picture with it \(with ?? -1), without \(without ?? -1), "
                + (good ? "OK" : "WRONG")
        )
        return good
    }

    static func unfiltered(_ display: SCDisplay) async -> Int? {
        let filter = SCContentFilter(display: display, excludingWindows: [])
        let configuration = SCStreamConfiguration()
        configuration.width = display.width / 4 * 2
        configuration.height = display.height / 4 * 2
        configuration.pixelFormat = PixelFormat.screen
        configuration.showsCursor = false
        return await withCheckedContinuation { reply in
            SCScreenshotManager.captureSampleBuffer(
                contentFilter: filter, configuration: configuration
            ) { buffer, _ in
                reply.resume(
                    returning: buffer.flatMap(CMSampleBufferGetImageBuffer)
                        .flatMap(Marker.count)
                )
            }
        }
    }

    static func wait(for wanted: Bool, on display: SCDisplay) async throws -> Int? {
        for _ in 0..<40 {
            if let found = await unfiltered(display),
                wanted ? found >= Marker.enough : found == 0
            {
                return found
            }
            try await Task.sleep(for: .milliseconds(500))
        }
        return nil
    }

    static let afterRelease: Set<FrameDrop> = [
        .savingBehind, .frontWindow, .browserAddressUnavailable, .frontChanged, .unknownApp,
        .blockedApp, .blockedSite, .away,
    ]

    static func run(
        label: String, seconds: Int, delay: Double, early: Bool, go: String
    ) async throws -> Bool {
        _ = await MainActor.run { NSApplication.shared }
        guard CGPreflightScreenCaptureAccess(), AXIsProcessTrusted() else {
            say("browse \(label): NOT ALLOWED")
            return false
        }
        guard
            let browser = NSWorkspace.shared.runningApplications.first(where: {
                $0.bundleIdentifier == BrowsePlan.browserID
            }),
            BrowserDetection.shared.kind(
                processID: browser.processIdentifier, bundleID: BrowsePlan.browserID
            ) == .browser
        else {
            say("browse \(label): THE MADE-UP BROWSER IS NOT SEEN AS ONE")
            return false
        }
        let content = try await SCShareableContent.everything()
        guard let display = content.displays.first else { throw FrameSourceError.noDisplays }
        guard let shown = try await wait(for: true, on: display) else {
            say("browse \(label): THE SEARCH DID NOT FIND THE OPEN POP-UP")
            return false
        }
        let start = Date().addingTimeInterval(BrowsePlan.lead)
        try "\(start.timeIntervalSince1970)".write(
            toFile: go, atomically: true, encoding: .utf8
        )
        guard let hidden = try await wait(for: false, on: display) else {
            say("browse \(label): THE SEARCH FOUND A POP-UP WHEN NONE WAS OPEN")
            return false
        }
        guard SlowFilter.shared.install(seconds: delay, early: early) else {
            say("browse \(label): COULD NOT SLOW FILTER CHANGES")
            return false
        }
        let folder = try scratch("browse")
        defer { try? FileManager.default.removeItem(at: folder) }
        let context = try VideoRuns.context(folder, tier: .heavy)
        let popUps = BrowsePlan.popUps(seconds: seconds)
        let watch = PopUpWatch(popUps: popUps, start: start)
        let detection = BrowserDetection(config: context.config)
        let frames = FrameRecorder(
            context: context,
            source: WatchedSource(ScreenCaptureFrameSource(detection: detection), watch: watch),
            frontWindow: AccessibilityFrontWindowCheck(
                exclusions: context.config.exclusions, detection: detection
            )
        )
        await frames.apply(RecordingState())
        try await frames.start()
        var openShots = 0
        var foundOpen = 0
        var foundClosed = 0
        var failedShots = 0
        var next = 10.0
        while Date().timeIntervalSince(start) < Double(seconds) {
            try await Task.sleep(for: .milliseconds(250))
            let at = Date().timeIntervalSince(start)
            guard at >= next else { continue }
            next += 10
            let settled = popUps.contains { at >= $0.at + 0.5 && at + 0.5 <= $0.at + $0.life }
            let found = await unfiltered(display)
            if found == nil { failedShots += 1 }
            if settled { openShots += 1 }
            if (found ?? 0) >= Marker.enough {
                if settled { foundOpen += 1 } else { foundClosed += 1 }
            }
        }
        let tally = await frames.ledger.snapshot
        let slow = SlowFilter.shared.seen
        let reasons = FilterChangeCount.shared.lines.filter { !$0.hasPrefix("policy") }
        let line = await frames.statusLine()
        let counts = await frames.frameCounts()
        await frames.stop()
        let seen = watch.seen
        let late = tally.drops.filter { afterRelease.contains($0.key) }.values.reduce(0, +)
        let through = tally.released - late
        let lost = tally.dropped
        let waiting = tally.received - through - lost
        let share = Double(lost) / Double(max(1, tally.received)) * 100
        say("browse \(label) status \(line.prefix(200)) kept \(counts.kept)")
        for reason in reasons { say("browse \(label) filter \(reason)") }
        for (reason, count) in tally.drops.sorted(by: { $0.value > $1.value }) {
            say("browse \(label) dropped \(count) \(reason.rawValue)")
        }
        say(
            "browse \(label) changes asked \(slow.asked) failed \(slow.failed) "
                + "seconds each \(spread(slow.total)) of which macOS \(spread(slow.system))"
        )
        say(
            "browse \(label) search control: open pop-up \(shown) samples, none open \(hidden); "
                + "during the run found in \(foundOpen) of \(openShots) unfiltered pictures "
                + "with one open, "
                + "\(foundClosed) at other times, \(failedShots) failed"
        )
        for mark in seen.marked.prefix(8) {
            say("browse \(label) POP-UP SHOWN at \(f(mark.at)) s, \(mark.samples) samples")
        }
        say(
            "browse \(label) RESULT received \(tally.received) let_through \(through) lost \(lost) "
                + "(\(f(share))%) waiting \(waiting) filter_changes \(slow.asked) "
                + "pop-ups \(popUps.count) released \(tally.released) searched "
                + "\(seen.pictures - seen.unsearched) taken_while_one_was_open \(seen.whileOpen) "
                + "showing_a_pop-up \(seen.marked.count) faint \(seen.faint)"
        )
        return tally.received > 0 && slow.asked > 0
    }
}

@MainActor
final class BrowseStage {
    private let page: NSWindow
    private let text = NSTextField(wrappingLabelWithString: "")
    private let go: String
    private let popUps: [PopUp]
    private let mayPost = CGPreflightPostEventAccess()
    private var random = Seeded(state: 5)
    private var number = 0
    private var body: [String] = []
    private var control: NSWindow?
    private var open: [Int: NSWindow] = [:]
    private var opened = 0
    private var began: Double?
    private var step = 0

    init(seconds: Int, go: String) {
        self.go = go
        popUps = BrowsePlan.popUps(seconds: seconds)
        let screen = NSScreen.screens.first?.visibleFrame ?? .zero
        page = NSWindow(
            contentRect: NSRect(
                x: screen.minX + 40, y: screen.minY + 20,
                width: min(1_000, screen.width - 80), height: min(620, screen.height - 60)
            ),
            styleMask: [.titled, .closable, .resizable], backing: .buffered, defer: false
        )
        page.isReleasedWhenClosed = false
        text.frame = page.contentView?.bounds.insetBy(dx: 20, dy: 20) ?? .zero
        page.contentView?.addSubview(text)
        visit()
        page.makeKeyAndOrderFront(nil)
        control = popUp(small: false, index: 2)
    }

    static func run(seconds: Int, go: String) {
        let app = NSApplication.shared
        app.setActivationPolicy(.regular)
        let stage = BrowseStage(seconds: seconds, go: go)
        app.activate(ignoringOtherApps: true)
        let timer = Timer(timeInterval: 0.05, repeats: true) { _ in
            MainActor.assumeIsolated { stage.tick() }
        }
        RunLoop.main.add(timer, forMode: .common)
        say(
            "browsestage page \(stage.page.frame) pop-ups planned \(stage.popUps.count) "
                + "may_post \(stage.mayPost)"
        )
        app.run()
    }

    private func visit() {
        number += 1
        page.title = "Page \(number) of the generated notes"
        page.setAccessibilityDocument("http://127.0.0.1:8765/\(number).html")
        body = (0..<24).map { _ in
            (0..<12).map { _ in ScreenMaker.words.randomElement(using: &random) ?? "" }
                .joined(separator: " ")
        }
    }

    private func popUp(small: Bool, index: Int) -> NSWindow {
        let x = page.frame.midX + CGFloat(index % 6 * 40 - 100)
        let y = page.frame.midY
        let window = NSWindow(
            contentRect: small
                ? NSRect(x: x - 200, y: y + 160, width: 400, height: 80)
                : NSRect(x: x - 150, y: y - 130, width: 300, height: 220),
            styleMask: [.borderless], backing: .buffered, defer: false
        )
        window.isReleasedWhenClosed = false
        window.animationBehavior = .none
        window.hasShadow = false
        window.backgroundColor = NSColor(srgbRed: 1, green: 0, blue: 1, alpha: 1)
        window.orderFrontRegardless()
        return window
    }

    private func movePointer() {
        guard mayPost else { return }
        CGEvent(
            mouseEventSource: nil, mouseType: .mouseMoved,
            mouseCursorPosition: CGPoint(x: step % 200 == 0 ? 640 : 643, y: 400),
            mouseButton: .left
        )?.post(tap: .cghidEventTap)
    }

    private func tick() {
        step += 1
        if step % 100 == 0 { movePointer() }
        if step % 4 == 0 {
            body[step / 4 % body.count] = "Line changed \(step) times while reading"
            text.stringValue = body.joined(separator: "\n")
        }
        guard let began else {
            guard let written = try? String(contentsOfFile: go, encoding: .utf8) else { return }
            began = Double(written)
            control?.close()
            control = nil
            return
        }
        let now = Date().timeIntervalSince1970 - began
        if now > Double(number) * BrowsePlan.pageEvery { visit() }
        while opened < popUps.count, popUps[opened].at <= now {
            open[opened] = popUp(small: popUps[opened].small, index: opened)
            opened += 1
        }
        for (index, window) in open where popUps[index].at + popUps[index].life <= now {
            window.close()
            open[index] = nil
        }
    }
}
