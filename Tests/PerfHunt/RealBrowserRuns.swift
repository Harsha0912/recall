import AppKit
import CoreMedia
import CoreVideo
import Foundation
import RecallCore
import ScreenCaptureKit

@testable import RecallScreen
@testable import RecallStorage

struct BrowserWindow: Sendable {
    var id: UInt32
    var frame: CGRect
    var title: String
}

struct Colours: Sendable {
    var leftOut = 0
    var newWindow = 0
    var page = 0
    var covered: [UInt32: Double] = [:]
}

final class WindowDiary: @unchecked Sendable {
    private let lock = NSLock()
    private let processID: Int32
    private var entries: [(at: Date, windows: [BrowserWindow])] = []
    private var running = true

    init(processID: Int32) {
        self.processID = processID
        Thread.detachNewThread { [self] in
            while lock.withLock({ running }) {
                let now = Self.list(processID)
                lock.withLock { entries.append((at: Date(), windows: now)) }
                usleep(50_000)
            }
        }
    }

    func stop() { lock.withLock { running = false } }

    var all: [(at: Date, windows: [BrowserWindow])] { lock.withLock { entries } }

    func untitled(openAround time: Date) -> [BrowserWindow] {
        let near = lock.withLock {
            entries.suffix(400).filter { abs($0.at.timeIntervalSince(time)) <= 0.2 }
        }
        guard let first = near.first, near.count >= 4 else { return [] }
        return first.windows.filter { window in
            window.title.isEmpty
                && near.allSatisfy { entry in
                    entry.windows.contains {
                        $0.id == window.id && $0.title.isEmpty && $0.frame == window.frame
                    }
                }
        }
    }

    func page(at time: Date) -> CGRect? {
        lock.withLock {
            entries.last { $0.at <= time }?.windows.first { $0.title.contains("Generated notes") }?.frame
        }
    }

    static func list(_ processID: Int32) -> [BrowserWindow] {
        let all =
            CGWindowListCopyWindowInfo([.optionOnScreenOnly], kCGNullWindowID) as? [[String: Any]]
            ?? []
        return all.compactMap { window in
            guard (window[kCGWindowOwnerPID as String] as? NSNumber)?.int32Value == processID,
                let id = (window[kCGWindowNumber as String] as? NSNumber)?.uint32Value,
                let bounds = window[kCGWindowBounds as String] as? NSDictionary,
                let frame = CGRect(dictionaryRepresentation: bounds as CFDictionary)
            else { return nil }
            return BrowserWindow(
                id: id, frame: frame, title: window[kCGWindowName as String] as? String ?? ""
            )
        }
    }
}

struct Mark: Sendable {
    var name: String
    var at: Date
}

enum Marks {
    static func read() -> [Mark] {
        guard let path = ProcessInfo.processInfo.environment["PERF_MARKS"],
            let text = try? String(contentsOfFile: path, encoding: .utf8)
        else { return [] }
        return text.split(separator: "\n").compactMap { line in
            let parts = line.split(separator: " ")
            guard parts.count == 2, let time = Double(parts[1]) else { return nil }
            return Mark(name: String(parts[0]), at: Date(timeIntervalSince1970: time))
        }
    }
}

struct Picture: Sendable {
    var origin: FrameOrigin
    var named: Bool
    var drawn: Date
    var display: UInt32
    var colours: Colours
    var checked: Int
}

final class RealWatch: @unchecked Sendable {
    private let lock = NSLock()
    private let diary: WindowDiary
    private let displays: [UInt32: CGRect]
    private var kept: [Picture] = []
    private var unsearched = 0

    init(diary: WindowDiary, displays: [UInt32: CGRect]) {
        self.diary = diary
        self.displays = displays
    }

    var seen: (pictures: [Picture], unsearched: Int) {
        lock.withLock { (pictures: kept, unsearched: unsearched) }
    }

    static func colours(
        in buffer: CVPixelBuffer, display: CGRect, regions: [UInt32: CGRect]
    ) -> Colours? {
        var found = Colours()
        var other: [UInt32: Int] = [:]
        var total: [UInt32: Int] = [:]
        let wide = Double(CVPixelBufferGetWidth(buffer) / 2)
        let high = Double(CVPixelBufferGetHeight(buffer) / 2)
        let size = Marker.scan(buffer) { x, y, sample in
            if sample.blue >= 175, sample.red >= 190 { found.leftOut += 1 }
            if sample.blue <= 75, sample.red <= 75 { found.newWindow += 1 }
            let point = CGPoint(
                x: display.minX + (Double(x) + 0.5) / wide * display.width,
                y: display.minY + (Double(y) + 0.5) / high * display.height
            )
            let isPage = (146...184).contains(sample.blue) && (86...120).contains(sample.red)
            if isPage { found.page += 1 }
            guard !regions.isEmpty else { return }
            for (id, region) in regions where region.contains(point) {
                total[id, default: 0] += 1
                if !isPage { other[id, default: 0] += 1 }
            }
        }
        guard size != nil else { return nil }
        for (id, count) in total where count >= 100 {
            found.covered[id] = Double(other[id] ?? 0) / Double(count)
        }
        return found
    }

    static func regions(at drawn: Date, on display: CGRect, diary: WindowDiary) -> [UInt32: CGRect]
    {
        var regions: [UInt32: CGRect] = [:]
        if let page = diary.page(at: drawn) {
            let plain = CGRect(
                x: page.minX + 210, y: page.minY + 135, width: page.width - 230,
                height: page.height - 175
            )
            for window in diary.untitled(openAround: drawn) {
                let shared = window.frame.intersection(plain).intersection(display)
                if !shared.isNull, shared.width >= 40, shared.height >= 30 {
                    regions[window.id] = shared
                }
            }
        }
        return regions
    }

    static func namesWindows(_ filter: FilterInEffect?) -> Bool {
        guard let filter else { return false }
        let named = Mirror(reflecting: filter).children.first { $0.label == "windowByWindow" }
        return (named?.value as? Set<Int32>)?.isEmpty == false
    }

    func look(_ frame: ScreenFrame) {
        let age = (ContinuousClock.now - (frame.drawnAt ?? frame.heldAt)) / .seconds(1)
        let drawn = Date().addingTimeInterval(-age)
        guard let display = displays[frame.displayID] else {
            lock.withLock { unsearched += 1 }
            return
        }
        let regions = Self.regions(at: drawn, on: display, diary: diary)
        let found = Self.colours(in: frame.pixelBuffer, display: display, regions: regions)
        lock.withLock {
            guard let found else {
                unsearched += 1
                return
            }
            kept.append(
                Picture(
                    origin: frame.origin, named: Self.namesWindows(frame.filter),
                    drawn: drawn, display: frame.displayID, colours: found,
                    checked: found.covered.count
                )
            )
        }
    }
}

final class RealSource: FrameSource, @unchecked Sendable {
    private let source: ScreenCaptureFrameSource
    private let watch: RealWatch

    init(_ source: ScreenCaptureFrameSource, watch: RealWatch) {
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

final class RequestCount: @unchecked Sendable {
    static let shared = RequestCount()
    typealias Answer = @convention(block) (CMSampleBuffer?, NSError?) -> Void
    typealias Original =
        @convention(c) (AnyObject, Selector, AnyObject, AnyObject, @escaping Answer) -> Void

    static let ownDepth = 3

    private let lock = NSLock()
    private var counts: [String: (asked: Int, answered: Int, failed: Int)] = [:]

    var seen: [String: (asked: Int, answered: Int, failed: Int)] { lock.withLock { counts } }

    static func place(_ rect: CGRect) -> String {
        "\(Int(rect.minX)),\(Int(rect.minY)) \(Int(rect.width))x\(Int(rect.height))"
    }

    private func add(_ place: String, asked: Int = 0, answered: Int = 0, failed: Int = 0) {
        lock.withLock {
            var mine = counts[place] ?? (asked: 0, answered: 0, failed: 0)
            mine.asked += asked
            mine.answered += answered
            mine.failed += failed
            counts[place] = mine
        }
    }

    func install() -> Bool {
        let selector = NSSelectorFromString(
            "captureSampleBufferWithFilter:configuration:completionHandler:"
        )
        guard let method = class_getClassMethod(SCScreenshotManager.self, selector) else {
            return false
        }
        nonisolated(unsafe) let original = unsafeBitCast(
            method_getImplementation(method), to: Original.self
        )
        let replacement:
            @convention(block) (AnyObject, AnyObject, AnyObject, AnyObject?) -> Void = {
                owner, filter, configuration, handler in
                nonisolated(unsafe) let kept = (handler as? NSObject).map {
                    $0.copy() as AnyObject
                }
                let isOwn =
                    (configuration as? SCStreamConfiguration)?.queueDepth == Self.ownDepth
                let place = (filter as? SCContentFilter).map { Self.place($0.contentRect) } ?? "?"
                if !isOwn { self.add(place, asked: 1) }
                original(owner, selector, filter, configuration) { buffer, error in
                    if !isOwn {
                        let worked = buffer != nil && error == nil
                        self.add(place, answered: worked ? 1 : 0, failed: worked ? 0 : 1)
                    }
                    if let kept { unsafeBitCast(kept, to: Answer.self)(buffer, error) }
                }
            }
        method_setImplementation(
            method, imp_implementationWithBlock(unsafeBitCast(replacement, to: AnyObject.self))
        )
        return true
    }
}

enum RealBrowserRuns {
    static let covers = 0.4
    static let leaving: Set<String> = ["Left out", "Private Browsing"]

    static func state(checkedOnly: Bool, steady: Bool) throws -> RecordingState? {
        var plain = RecordingState()
        plain.visualTrial = VisualTrial(steadySampling: steady)
        guard checkedOnly else { return plain }
        let json = #"{"visualTrial":{"checkedBrowserWindows":true,"steadySampling":STEADY}}"#
            .replacingOccurrences(of: "STEADY", with: steady ? "true" : "false")
        let state = try JSONDecoder().decode(RecordingState.self, from: Data(json.utf8))
        let back = String(decoding: try JSONEncoder().encode(state), as: UTF8.self)
        return back.contains("\"checkedBrowserWindows\":true") ? state : nil
    }

    static func control(_ display: SCDisplay, _ area: CGRect) async -> Colours? {
        let filter = SCContentFilter(display: display, excludingWindows: [])
        let configuration = SCStreamConfiguration()
        configuration.width = display.width / 4 * 2
        configuration.height = display.height / 4 * 2
        configuration.pixelFormat = PixelFormat.screen
        configuration.showsCursor = false
        configuration.queueDepth = RequestCount.ownDepth
        return await withCheckedContinuation { reply in
            SCScreenshotManager.captureSampleBuffer(
                contentFilter: filter, configuration: configuration
            ) { buffer, _ in
                reply.resume(
                    returning: buffer.flatMap(CMSampleBufferGetImageBuffer).flatMap {
                        RealWatch.colours(in: $0, display: area, regions: [:])
                    }
                )
            }
        }
    }

    static func run(
        label: String, bundleID: String, delay: Double, checkedOnly: Bool, stopFile: String,
        steady: Bool
    ) async throws -> Bool {
        _ = await MainActor.run { NSApplication.shared }
        guard CGPreflightScreenCaptureAccess(), AXIsProcessTrusted() else {
            say("real \(label): NOT ALLOWED")
            return false
        }
        guard let state = try state(checkedOnly: checkedOnly, steady: steady) else {
            say("real \(label): THIS COMMIT DOES NOT HAVE THE SWITCH")
            return false
        }
        guard
            let browser = NSRunningApplication.runningApplications(withBundleIdentifier: bundleID)
                .first
        else {
            say("real \(label): THE BROWSER IS NOT RUNNING")
            return false
        }
        let content = try await SCShareableContent.everything()
        guard let first = content.displays.first else { throw FrameSourceError.noDisplays }
        let displays = Dictionary(
            content.displays.map { ($0.displayID, $0.frame) }, uniquingKeysWith: { $1 }
        )
        for (id, frame) in displays.sorted(by: { $0.key < $1.key }) {
            let bounds = CGDisplayBounds(id)
            say(
                "real \(label) display \(id) ScreenCaptureKit \(RequestCount.place(frame)) "
                    + "CGDisplayBounds \(RequestCount.place(bounds)) "
                    + (frame == bounds ? "SAME" : "DIFFERENT")
            )
        }
        guard RequestCount.shared.install() else {
            say("real \(label): COULD NOT COUNT REQUESTED PICTURES")
            return false
        }
        guard SlowFilter.shared.install(seconds: delay, early: false) else {
            say("real \(label): COULD NOT SLOW FILTER CHANGES")
            return false
        }
        let folder = try scratch("real")
        defer { try? FileManager.default.removeItem(at: folder) }
        var exclusions = ExclusionList.defaults
        exclusions.hosts.append("localhost")
        let context = CaptureContext(
            config: RecallConfig(
                dataDirectory: folder, exclusions: exclusions, transcriptionTier: .heavy
            ),
            hardware: .heavy,
            database: try RecallDatabase.open(in: folder, keyStore: InMemoryKeyStore()),
            mediaFiles: LazyMediaFiles {
                try EncryptedFileStore(dataDirectory: folder, key: DatabaseKey.random())
            }
        )
        let diary = WindowDiary(processID: browser.processIdentifier)
        let watch = RealWatch(diary: diary, displays: displays)
        let detection = BrowserDetection(config: context.config)
        let frames = FrameRecorder(
            context: context,
            source: RealSource(ScreenCaptureFrameSource(detection: detection), watch: watch),
            frontWindow: AccessibilityFrontWindowCheck(
                exclusions: exclusions, detection: detection
            )
        )
        await frames.apply(state)
        try await frames.start()
        let began = Date()
        let isSteady = await frames.trialInEffect.steadySampling
        guard await frames.capturing, isSteady == steady else {
            await frames.stop()
            say("real \(label): NOT RECORDING AS ASKED, steady \(isSteady)")
            return false
        }
        say("real \(label) READY, recorder says steady \(isSteady ? "ON" : "OFF")")
        var tallies: [(at: Date, tally: FrameTally)] = []
        var next = Date()
        var shots = 0
        var leftOutShots = 0
        var newShots = 0
        while !FileManager.default.fileExists(atPath: stopFile),
            Date().timeIntervalSince(began) < 420
        {
            try await Task.sleep(for: .milliseconds(500))
            tallies.append((at: Date(), tally: await frames.ledger.snapshot))
            guard Date() >= next else { continue }
            next = Date().addingTimeInterval(2)
            guard let found = await control(first, first.frame) else { continue }
            shots += 1
            if found.leftOut >= Marker.enough { leftOutShots += 1 }
            if found.newWindow >= Marker.enough { newShots += 1 }
        }
        let tally = await frames.ledger.snapshot
        await frames.stop()
        diary.stop()
        let slow = SlowFilter.shared.seen
        report(label, watch: watch, diary: diary, began: began)
        stretches(label, tallies: tallies, pictures: watch.seen.pictures)
        for (place, mine) in RequestCount.shared.seen.sorted(by: { $0.key < $1.key }) {
            let id = displays.first { RequestCount.place($0.value) == place }?.key
            let kept = watch.seen.pictures.count { $0.origin == .snapshot && $0.display == id }
            say(
                "real \(label) requested pictures on \(place) display \(id.map(String.init) ?? "?"): "
                    + "asked \(mine.asked), macOS answered \(mine.answered), failed \(mine.failed), "
                    + "let through \(kept), refused \(mine.answered - kept)"
            )
        }
        if RequestCount.shared.seen.isEmpty { say("real \(label) requested pictures: NONE ASKED") }
        for line in tally.lines { say("real \(label) ledger \(line)") }
        for (reason, count) in tally.drops.sorted(by: { $0.value > $1.value }) {
            say("real \(label) dropped \(count) \(reason.rawValue)")
        }
        let late = tally.drops.filter { BrowseRuns.afterRelease.contains($0.key) }
            .values.reduce(0, +)
        say(
            "real \(label) changes asked \(slow.asked) failed \(slow.failed) seconds each "
                + "\(spread(slow.total)) of which macOS \(spread(slow.system))"
        )
        say(
            "real \(label) control: \(shots) unfiltered pictures, \(leftOutShots) showed a page to "
                + "leave out, \(newShots) a new window"
        )
        let share = Double(tally.dropped) / Double(max(1, tally.received)) * 100
        say(
            "real \(label) RESULT switch \(checkedOnly ? "on" : "off") steady "
                + "\(steady ? "on" : "off") delay \(f(delay)) "
                + "received \(tally.received) let_through \(tally.released - late) "
                + "lost \(tally.dropped) (\(f(share))%)"
        )
        return tally.received > 0 && leftOutShots > 0 && newShots > 0
    }

    static func stretches(
        _ label: String, tallies: [(at: Date, tally: FrameTally)], pictures: [Picture]
    ) {
        let marks = Marks.read().filter { !$0.name.hasPrefix("step-") }.map { ($0.name, $0.at) }
        for (mark, following) in zip(marks, marks.dropFirst()) {
            guard let first = tallies.first(where: { $0.at >= mark.1 })?.tally,
                let last = tallies.last(where: { $0.at <= following.1 })?.tally
            else { continue }
            let mine = pictures.filter { $0.drawn >= mark.1 && $0.drawn < following.1 }
            let withPage = mine.count { $0.colours.page >= 2_000 }
            let drops = last.drops.compactMap { reason, count -> String? in
                let added = count - (first.drops[reason] ?? 0)
                return added > 0 ? "\(added) \(reason.rawValue)" : nil
            }
            say(
                "real \(label) sound stretch \(mark.0) "
                    + "\(f(following.1.timeIntervalSince(mark.1))) s: "
                    + "received \(last.received - first.received) "
                    + "lost \(last.dropped - first.dropped) "
                    + "(\(drops.sorted().joined(separator: ", "))), let through by the hold "
                    + "\(mine.count), of those with the page \(withPage)"
            )
        }
    }

    static func report(_ label: String, watch: RealWatch, diary: WindowDiary, began: Date) {
        let (pictures, unsearched) = watch.seen
        let entries = diary.all
        func at(_ time: Date) -> String { f(time.timeIntervalSince(began)) }
        var firsts: [UInt32: Date] = [:]
        var lasts: [UInt32: Date] = [:]
        for entry in entries {
            for window in entry.windows
            where ["New window", "Second notes"].contains(window.title) {
                if firsts[window.id] == nil { firsts[window.id] = entry.at }
                lasts[window.id] = entry.at
            }
        }
        var missing: [Double] = []
        var never: [Double] = []
        for (id, opened) in firsts.sorted(by: { $0.value < $1.value }) {
            let closed = lasts[id] ?? opened
            let shown = pictures.first {
                $0.drawn >= opened && $0.drawn <= closed && $0.colours.newWindow >= Marker.enough
            }
            if let shown {
                missing.append(shown.drawn.timeIntervalSince(opened))
            } else {
                never.append(closed.timeIntervalSince(opened))
            }
        }
        let sorted = missing.sorted()
        let tenth = sorted.isEmpty ? 0 : sorted[min(sorted.count - 1, sorted.count * 9 / 10)]
        say(
            "real \(label) new windows \(firsts.count): missing middle "
                + "\(f(sorted.isEmpty ? 0 : sorted[sorted.count / 2])) s, slowest tenth "
                + "\(f(tenth)) s, longest \(f(sorted.last ?? 0)) s; never shown \(never.count) "
                + "(open \(never.map { f($0) }.joined(separator: ", ")) s); each "
                + "\(missing.map { f($0) }.joined(separator: ", "))"
        )
        var leaves: [(id: UInt32, title: String, from: Date, to: Date)] = []
        for entry in entries {
            for window in entry.windows where leaving.contains(where: window.title.hasPrefix) {
                if let last = leaves.lastIndex(where: { $0.id == window.id }),
                    entry.at.timeIntervalSince(leaves[last].to) < 1
                {
                    leaves[last].to = entry.at
                } else {
                    leaves.append(
                        (id: window.id, title: window.title, from: entry.at, to: entry.at)
                    )
                }
            }
        }
        let marked = pictures.filter { $0.colours.leftOut >= Marker.enough }
        for leave in leaves {
            let wrong = marked.filter {
                $0.drawn >= leave.from.addingTimeInterval(-1) && $0.drawn <= leave.to
            }
            let last = wrong.map { $0.drawn.timeIntervalSince(leave.from) }.max()
            let next = pictures.first { $0.drawn > leave.from && $0.colours.leftOut == 0 }
            say(
                "real \(label) leaving \(leave.title.prefix(16)) at \(at(leave.from)) s: accepted "
                    + "\(wrong.count) pictures, last \(last.map { f($0, 2) } ?? "never") s; "
                    + "next clean picture after "
                    + "\(next.map { f($0.drawn.timeIntervalSince(leave.from)) } ?? "none") s"
            )
        }
        let covered = pictures.filter { $0.colours.covered.values.contains { $0 > covers } }
        for picture in covered.prefix(6) {
            say("real \(label) COVERED at \(at(picture.drawn)) s \(picture.colours.covered)")
        }
        for picture in marked.prefix(6) {
            say(
                "real \(label) LEFT-OUT COLOUR at \(at(picture.drawn)) s, "
                    + "\(picture.colours.leftOut) samples, display \(picture.display)"
            )
        }
        for (name, origin) in [("stream", FrameOrigin.stream), ("screenshot", .snapshot)] {
            let mine = pictures.filter { $0.origin == origin }
            say(
                "real \(label) from \(name): \(mine.count) pictures, "
                    + "\(mine.count { $0.named }) with the new way in use, left-out colour "
                    + "\(mine.count { $0.colours.leftOut >= Marker.enough }), covered by a small window "
                    + "\(mine.count { $0.colours.covered.values.contains { $0 > covers } })"
            )
        }
        let checked = pictures.count { $0.checked > 0 }
        say(
            "real \(label) searched \(pictures.count), not searched \(unsearched), with the "
                + "left-out colour \(marked.count), taken over an open small window \(checked), "
                + "of those covered by it \(covered.count), leaves \(leaves.count)"
        )
    }
}
