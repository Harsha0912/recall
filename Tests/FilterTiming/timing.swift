import AppKit
import ScreenCaptureKit

let blocks = 20
let start = CACurrentMediaTime()
func now() -> Double { CACurrentMediaTime() - start }

final class Clock: NSView {
    override func draw(_ rect: NSRect) {
        let value = Int(now() * 1000)
        for bit in 0..<blocks {
            (value >> bit & 1 == 1 ? NSColor.white : .black).setFill()
            NSRect(x: bit * 20, y: 0, width: 20, height: 60).fill()
        }
    }
}

final class Plain: NSView {
    override func draw(_ rect: NSRect) {
        NSColor(srgbRed: 1, green: 0, blue: 1, alpha: 1).setFill()
        bounds.fill()
    }
}

struct Seen {
    let drawn, arrived, content: Double
    let shown: Bool
}

final class Pictures: NSObject, SCStreamOutput, SCStreamDelegate, @unchecked Sendable {
    let lock = NSLock()
    var seen: [Seen] = []
    var clock = CGPoint.zero
    var plain = CGPoint.zero
    var base = mach_timebase_info_data_t()

    override init() { mach_timebase_info(&base) }

    func stream(_ stream: SCStream, didOutputSampleBuffer sample: CMSampleBuffer, of type: SCStreamOutputType) {
        let arrived = now()
        guard
            let info = (CMSampleBufferGetSampleAttachmentsArray(sample, createIfNecessary: false)
                as? [[SCStreamFrameInfo: Any]])?.first,
            let status = info[.status] as? Int, status == SCFrameStatus.complete.rawValue,
            let ticks = info[.displayTime] as? UInt64,
            let pixels = CMSampleBufferGetImageBuffer(sample)
        else { return }
        CVPixelBufferLockBaseAddress(pixels, .readOnly)
        defer { CVPixelBufferUnlockBaseAddress(pixels, .readOnly) }
        let bytes = CVPixelBufferGetBaseAddress(pixels)!.assumingMemoryBound(to: UInt8.self)
        let row = CVPixelBufferGetBytesPerRow(pixels)
        func color(_ x: Double, _ y: Double) -> (Int, Int, Int) {
            let at = Int(y) * row + Int(x) * 4
            return (Int(bytes[at + 2]), Int(bytes[at + 1]), Int(bytes[at]))
        }
        var value = 0
        for bit in 0..<blocks where color(clock.x + Double(bit * 20 + 10), clock.y).1 > 127 {
            value |= 1 << bit
        }
        let (red, green, blue) = color(plain.x, plain.y)
        let drawn = Double(ticks) * Double(base.numer) / Double(base.denom) / 1e9 - start
        lock.withLock {
            seen.append(Seen(
                drawn: drawn, arrived: arrived, content: Double(value) / 1000,
                shown: red > 180 && green < 110 && blue > 180))
        }
    }

    func stream(_ stream: SCStream, didStopWithError error: Error) { print("STOPPED \(error)") }
}

@MainActor func window(_ frame: NSRect, _ view: NSView) -> NSWindow {
    let made = NSWindow(contentRect: frame, styleMask: .borderless, backing: .buffered, defer: false)
    made.contentView = view
    made.orderFrontRegardless()
    return made
}

func ms(_ value: Double?) -> String { value.map { String(Int(($0 * 1000).rounded())) } ?? "-" }

@MainActor func measure() async throws {
    print("ACCESS \(CGPreflightScreenCaptureAccess())")
    let height = NSScreen.screens[0].frame.height
    let clock = Clock()
    let first = window(NSRect(x: 100, y: height - 260, width: 400, height: 60), clock)
    let second = window(NSRect(x: 100, y: height - 600, width: 400, height: 300), Plain())
    try await Task.sleep(for: .seconds(1))
    let content = try await SCShareableContent.excludingDesktopWindows(false, onScreenWindowsOnly: true)
    let display = content.displays.first { $0.displayID == CGMainDisplayID() } ?? content.displays[0]
    guard let target = content.windows.first(where: { Int($0.windowID) == second.windowNumber }) else {
        print("NO WINDOW"); return
    }
    let whole = SCContentFilter(display: display, excludingWindows: [])
    let without = SCContentFilter(display: display, excludingWindows: [target])
    var timer: Timer?
    for (name, interval, moves, load, count, wait) in [
        ("moving", 1.0 / 60, true, 0, 30, 1.8), ("still", 1.0 / 60, false, 0, 30, 1.8),
        ("busy", 1.0 / 60, true, 12, 30, 1.8), ("slow", 1.0, true, 0, 20, 3.5),
    ] {
        let pictures = Pictures()
        pictures.clock = CGPoint(x: 100, y: 230)
        pictures.plain = CGPoint(x: 300, y: 450)
        let setup = SCStreamConfiguration()
        setup.width = display.width
        setup.height = display.height
        setup.pixelFormat = kCVPixelFormatType_32BGRA
        setup.minimumFrameInterval = CMTime(seconds: interval, preferredTimescale: 600)
        setup.queueDepth = 4
        setup.showsCursor = false
        let stream = SCStream(filter: whole, configuration: setup, delegate: pictures)
        try stream.addStreamOutput(pictures, type: .screen, sampleHandlerQueue: DispatchQueue(label: "pictures"))
        timer?.invalidate()
        if moves {
            timer = Timer.scheduledTimer(withTimeInterval: 1.0 / 60, repeats: true) { _ in
                MainActor.assumeIsolated { clock.needsDisplay = true }
            }
        }
        let loads = try (0..<load).map { _ in
            let process = Process()
            process.executableURL = URL(fileURLWithPath: "/usr/bin/yes")
            process.standardOutput = FileHandle.nullDevice
            try process.run()
            return process
        }
        try await stream.startCapture()
        try await Task.sleep(for: .seconds(2))
        for index in 0..<(count * 2) {
            let hides = index % 2 == 0
            pictures.lock.withLock { pictures.seen = [] }
            try await Task.sleep(for: .seconds(0.3 + Double.random(in: 0..<0.3)))
            let called = now()
            try await stream.updateContentFilter(hides ? without : whole)
            let done = now()
            try await Task.sleep(for: .seconds(wait))
            let seen = pictures.lock.withLock { pictures.seen }
            let old = seen.last { $0.shown == hides }
            let new = seen.first { $0.shown != hides && $0.arrived > called }
            let wrong = seen.filter { $0.shown == hides && $0.drawn > done }
            let after = new.map { new in seen.filter { $0.shown == hides && $0.arrived > new.arrived }.count } ?? -1
            print("""
                CHANGE \(name) \(hides ? "hide" : "show") took=\(ms(done - called)) pictures=\(seen.count) \
                oldDrawn=\(ms(old.map { $0.drawn - done })) oldContent=\(ms(old.map { $0.content - done })) \
                oldArrived=\(ms(old.map { $0.arrived - done })) newDrawn=\(ms(new.map { $0.drawn - done })) \
                newContent=\(ms(new.map { $0.content - done })) newArrived=\(ms(new.map { $0.arrived - done })) \
                oldDrawnAfterDone=\(wrong.count) oldAfterNew=\(after)
                """)
        }
        loads.forEach { $0.terminate() }
        try await stream.stopCapture()
    }
    _ = first
}

setvbuf(stdout, nil, _IOLBF, 0)
let app = NSApplication.shared
app.setActivationPolicy(.accessory)
Task { @MainActor in
    do { try await measure(); print("MEASURED") } catch { print("FAILED \(error)") }
    exit(0)
}
app.run()
