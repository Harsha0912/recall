#!/bin/bash
folder=$(mktemp -d "${RUNNER_TEMP:?}/arrivals.XXXXXX") || exit 20
cat > "$folder/run.sh" <<'END_OF_RUN'
set -uo pipefail
here=$(cd "$(dirname "$0")" && pwd); work=${RUNNER_TEMP:?}; 
echo "MACOS $(sw_vers -productVersion) CPUS $(sysctl -n hw.ncpu) MEM_GB $(($(sysctl -n hw.memsize) / 1073741824)) MODEL $(sysctl -n hw.model)"
swiftc -O -parse-as-library -swift-version 6 "$here/arrivals.swift" -o "$work/arrivals" || exit 3
perl -e 'alarm shift; exec @ARGV' 2400 "$work/arrivals" 80; code=$?
echo "EXIT $code LOAD $(sysctl -n vm.loadavg)"
exit $code
END_OF_RUN
cat > "$folder/arrivals.swift" <<'END_OF_SWIFT'
import AppKit
import CoreMedia
import ScreenCaptureKit

struct Dice {
    var state: UInt64
    mutating func next() -> Double {
        state = state &* 6_364_136_223_846_793_005 &+ 1_442_695_040_888_963_407
        return Double(state >> 33) / Double(1 << 31)
    }
}

struct Picture {
    var shown: Double
    var arrived: Double
    var page: Int
    var step: Int
}

final class Page: NSView {
    var page = 0
    var step = 0
    override var isFlipped: Bool { true }
    override func draw(_ dirty: NSRect) {
        NSColor(white: page % 2 == 0 ? 0.95 : 0.8, alpha: 1).setFill()
        bounds.fill()
        for bit in 0..<16 {
            let value = bit < 8 ? page % 256 : step
            (value >> (bit % 8) & 1 == 1 ? NSColor.black : NSColor.white).setFill()
            NSRect(x: 40 + bit * 40, y: 40, width: 40, height: 40).fill()
        }
        NSColor.darkGray.setFill()
        for line in 0..<(step * 3 + 3) {
            let width = 200 + (line * 97 + page * 31) % 500
            NSRect(x: 40, y: 120 + line * 14, width: width, height: 8).fill()
        }
    }
}

final class Watcher: NSObject, SCStreamOutput, SCStreamDelegate, @unchecked Sendable {
    private let lock = NSLock()
    private var found: [Picture] = []
    private var stopped: String?
    private let scale: CGFloat
    private let origin: CGPoint

    init(scale: CGFloat, origin: CGPoint) {
        self.scale = scale
        self.origin = origin
    }

    var pictures: [Picture] { lock.withLock { found } }
    var problem: String? { lock.withLock { stopped } }
    func clear() { lock.withLock { found = [] } }

    func stream(_ stream: SCStream, didStopWithError error: any Error) {
        lock.withLock { stopped = "\(error)" }
    }

    func stream(
        _ stream: SCStream,
        didOutputSampleBuffer buffer: CMSampleBuffer,
        of type: SCStreamOutputType
    ) {
        let arrived = CACurrentMediaTime()
        guard type == .screen,
            let notes = CMSampleBufferGetSampleAttachmentsArray(buffer, createIfNecessary: false)
                as? [[SCStreamFrameInfo: Any]],
            let status = notes.first?[.status] as? Int,
            status == SCFrameStatus.complete.rawValue,
            let ticks = notes.first?[.displayTime] as? UInt64,
            let image = CMSampleBufferGetImageBuffer(buffer)
        else { return }
        let shown = CMTimeGetSeconds(CMClockMakeHostTimeFromSystemUnits(ticks))
        CVPixelBufferLockBaseAddress(image, .readOnly)
        defer { CVPixelBufferUnlockBaseAddress(image, .readOnly) }
        guard let base = CVPixelBufferGetBaseAddress(image) else { return }
        let row = CVPixelBufferGetBytesPerRow(image)
        var bits = 0
        for bit in 0..<16 {
            let x = Int((origin.x + CGFloat(60 + bit * 40)) * scale)
            let y = Int((origin.y + 60) * scale)
            guard x < CVPixelBufferGetWidth(image), y < CVPixelBufferGetHeight(image) else {
                return
            }
            if base.load(fromByteOffset: y * row + x * 4 + 1, as: UInt8.self) < 128 {
                bits |= 1 << bit
            }
        }
        let picture = Picture(
            shown: shown, arrived: arrived, page: bits & 255, step: bits >> 8
        )
        lock.withLock { found.append(picture) }
    }
}

func percentile(_ values: [Double], _ share: Double) -> Double {
    guard !values.isEmpty else { return .nan }
    let sorted = values.sorted()
    return sorted[min(sorted.count - 1, Int(Double(sorted.count) * share))]
}

func burn(_ seconds: Double, threads: Int) {
    for _ in 0..<threads {
        Thread.detachNewThread {
            let end = CACurrentMediaTime() + seconds
            var sum = 0.0
            while CACurrentMediaTime() < end { sum += sin(sum) + 1 }
            if sum == .infinity { print("never") }
        }
    }
}

@MainActor
func run(pages: Int, rate: Double, slow: Bool, busy: Bool, seed: UInt64) async throws {
    let content = try await SCShareableContent.excludingDesktopWindows(
        false, onScreenWindowsOnly: true
    )
    guard let display = content.displays.first, let screen = NSScreen.screens.first else {
        throw CocoaError(.featureUnsupported)
    }
    let place = NSRect(x: 60, y: 60, width: 760, height: 620)
    let window = NSWindow(
        contentRect: place, styleMask: .borderless, backing: .buffered, defer: false
    )
    window.isReleasedWhenClosed = false
    window.level = .floating
    let view = Page(frame: NSRect(origin: .zero, size: place.size))
    window.contentView = view
    view.page = 170
    view.step = 85
    window.orderFrontRegardless()
    defer { window.close() }
    let scale = screen.backingScaleFactor
    let top = CGPoint(x: place.minX, y: screen.frame.height - place.maxY)
    let watcher = Watcher(scale: scale, origin: top)
    let configuration = SCStreamConfiguration()
    configuration.width = Int(screen.frame.width * scale)
    configuration.height = Int(screen.frame.height * scale)
    configuration.pixelFormat = kCVPixelFormatType_32BGRA
    configuration.minimumFrameInterval = CMTime(seconds: 1 / rate, preferredTimescale: 600)
    configuration.showsCursor = false
    configuration.queueDepth = 4
    let stream = SCStream(
        filter: SCContentFilter(display: display, excludingWindows: []),
        configuration: configuration,
        delegate: watcher
    )
    try stream.addStreamOutput(
        watcher, type: .screen, sampleHandlerQueue: DispatchQueue(label: "pictures")
    )
    try await stream.startCapture()
    try await Task.sleep(for: .seconds(3))
    let early = watcher.pictures
    guard let test = early.last, test.page == 170, test.step == 85 else {
        let seen = early.last.map { "page \($0.page) step \($0.step)" } ?? "nothing"
        print("RESULT no readable picture, \(early.count) came, saw \(seen),",
            "problem \(watcher.problem ?? "none")")
        exit(9)
    }
    print("START display \(display.width)x\(display.height) scale \(scale), pictures are readable")
    var dice = Dice(state: seed)
    let shortest = 1 / rate - 0.01
    var keptAt: Double?
    var keptCode = -1
    var lost = 0
    var never = 0
    var several = 0
    var lastDrops = 0
    var delays: [Double] = []
    var firstDelays: [Double] = []
    var gaps: [Double] = []
    var shownGaps: [Double] = []
    for number in 1...pages {
        watcher.clear()
        let length = slow ? 1 + 4 * dice.next() : 0.2 + 1.3 * dice.next()
        let count = 1 + Int(dice.next() * 8)
        let times = (0..<count).map { _ in dice.next() * length }.sorted() + [length]
        let began = CACurrentMediaTime()
        if busy { burn(min(length, 0.8), threads: ProcessInfo.processInfo.activeProcessorCount) }
        view.page = number
        view.step = 0
        view.display()
        for (index, time) in times.enumerated() {
            let wait = began + time - CACurrentMediaTime()
            if wait > 0 { try await Task.sleep(for: .seconds(wait)) }
            view.step = index + 1
            view.display()
        }
        try await Task.sleep(for: .seconds(1 / rate + 1.5 + dice.next()))
        let last = times.count
        let pictures = watcher.pictures.filter { $0.page == number % 256 }
        var hasLast = false
        for (index, picture) in pictures.enumerated() {
            let delay = picture.arrived - picture.shown
            if index == 0 { firstDelays.append(delay) } else { delays.append(delay) }
            if index > 0 {
                gaps.append(picture.arrived - pictures[index - 1].arrived)
                shownGaps.append(picture.shown - pictures[index - 1].shown)
            }
            let code = picture.page * 256 + picture.step
            guard code != keptCode,
                keptAt.map({ picture.arrived - $0 >= shortest }) ?? true
            else { continue }
            keptAt = picture.arrived
            keptCode = code
            if picture.step == last { hasLast = true }
        }
        if pictures.count > 1 { several += 1 }
        let came = pictures.contains { $0.step == last }
        if !came { never += 1 }
        if came, !hasLast {
            lost += 1
            lastDrops += pictures.count > 1 ? 1 : 0
        }
        if number % 25 == 0 {
            print("SOFAR pages \(number) lost \(lost) neverCame \(never)")
            fflush(nil)
        }
        if let problem = watcher.problem {
            print("RESULT stopped early at page \(number): \(problem)")
            exit(8)
        }
    }
    try await stream.stopCapture()
    func ms(_ values: [Double]) -> String {
        [0.05, 0.5, 0.95, 0.99].map { String(format: "%.1f", percentile(values, $0) * 1_000) }
            .joined(separator: "/")
    }
    let tooEarly = gaps.filter { $0 < shortest }.count
    print(
        "RESULT rate \(rate) \(slow ? "slow" : "quick") \(busy ? "busy" : "calm")",
        "pages \(pages) lost \(lost)", String(format: "%.1f%%", 100 * Double(lost) / Double(pages)),
        "neverCame \(never) severalPictures \(several) lostWithSeveral \(lastDrops)",
        "firstDelayMs \(ms(firstDelays)) laterDelayMs \(ms(delays))",
        "gapMs \(ms(gaps)) shownGapMs \(ms(shownGaps)) tooEarly \(tooEarly) of \(gaps.count)"
    )
    fflush(nil)
}

@main
struct Arrivals {
    @MainActor
    static func main() {
        guard CGPreflightScreenCaptureAccess() else {
            print("RESULT no screen access")
            exit(9)
        }
        let app = NSApplication.shared
        app.setActivationPolicy(.accessory)
        let pages = CommandLine.arguments.dropFirst().first.flatMap { Int($0) } ?? 80
        Task { @MainActor in
            do {
                for (index, kind) in [
                    (1.0, false, false), (1.0, false, true), (1.0, true, false), (1.0, true, true),
                    (0.5, false, false), (0.5, false, true),
                ].enumerated() {
                    try await run(
                        pages: kind.0 == 1 ? pages : pages / 2,
                        rate: kind.0,
                        slow: kind.1,
                        busy: kind.2,
                        seed: UInt64(11 + index)
                    )
                }
                print("ARRIVALS FINISHED")
                exit(0)
            } catch {
                print("RESULT failed: \(error)")
                exit(7)
            }
        }
        app.run()
    }
}
END_OF_SWIFT
bash "$folder/run.sh"
code=$?
rm -rf "$folder"
echo "CHECKS: 1 ran, $((code != 0)) failed"
exit $((code != 0))
