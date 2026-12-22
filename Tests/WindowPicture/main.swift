import AppKit
import ScreenCaptureKit

let blocks = 20
let start = CACurrentMediaTime()
func now() -> Double { CACurrentMediaTime() - start }

final class Clock: NSView {
    override func draw(_ rect: NSRect) {
        NSColor(srgbRed: 0, green: 0, blue: 1, alpha: 1).setFill()
        bounds.fill()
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

final class Output: NSObject, SCStreamOutput, SCStreamDelegate, @unchecked Sendable {
    let lock = NSLock()
    var arrivals: [Double] = []
    func stream(
        _ stream: SCStream, didOutputSampleBuffer sample: CMSampleBuffer, of type: SCStreamOutputType
    ) {
        lock.withLock { arrivals.append(now()) }
    }
    func stream(_ stream: SCStream, didStopWithError error: Error) { print("STOPPED \(error)") }
}

final class Changes: @unchecked Sendable {
    let lock = NSLock()
    var spans: [(Double, Double)] = []
    var running = false
    var stop = false
}

struct Look {
    var width: Int
    var height: Int
    var content: Double?
    var blue: Bool
    var magentaShare: Double
    var blackShare: Double
}

func look(_ image: CGImage, clockAt: CGPoint) -> Look {
    let width = image.width
    let height = image.height
    var bytes = [UInt8](repeating: 0, count: width * height * 4)
    let context = CGContext(
        data: &bytes, width: width, height: height, bitsPerComponent: 8, bytesPerRow: width * 4,
        space: CGColorSpace(name: CGColorSpace.sRGB)!,
        bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue)!
    context.draw(image, in: CGRect(x: 0, y: 0, width: width, height: height))
    func color(_ x: Int, _ y: Int) -> (Int, Int, Int) {
        guard x >= 0, y >= 0, x < width, y < height else { return (0, 0, 0) }
        let at = (y * width + x) * 4
        return (Int(bytes[at]), Int(bytes[at + 1]), Int(bytes[at + 2]))
    }
    var value = 0
    for bit in 0..<blocks where color(Int(clockAt.x) + bit * 20 + 10, Int(clockAt.y)).1 > 127 {
        value |= 1 << bit
    }
    let ground = color(Int(clockAt.x) + 200, Int(clockAt.y) - 100)
    var magenta = 0
    var black = 0
    var total = 0
    for y in stride(from: 0, to: height, by: 8) {
        for x in stride(from: 0, to: width, by: 8) {
            let (r, g, b) = color(x, y)
            total += 1
            if r > 180, g < 110, b > 180 { magenta += 1 }
            if r < 12, g < 12, b < 12 { black += 1 }
        }
    }
    return Look(
        width: width, height: height, content: Double(value) / 1000,
        blue: ground.2 > 180 && ground.0 < 90, magentaShare: Double(magenta) / Double(total),
        blackShare: Double(black) / Double(total))
}

@MainActor func window(_ frame: NSRect, _ view: NSView, level: NSWindow.Level = .normal) -> NSWindow
{
    let made = NSWindow(
        contentRect: frame, styleMask: .borderless, backing: .buffered, defer: false)
    made.isReleasedWhenClosed = false
    made.level = level
    made.contentView = view
    made.orderFrontRegardless()
    return made
}

func ms(_ value: Double) -> String { String(Int((value * 1000).rounded())) }
func spread(_ values: [Double]) -> String {
    guard !values.isEmpty else { return "none" }
    let sorted = values.sorted()
    func at(_ share: Double) -> Double { sorted[min(sorted.count - 1, Int(share * Double(sorted.count)))] }
    return "n=\(sorted.count) median=\(ms(at(0.5))) p90=\(ms(at(0.9))) max=\(ms(sorted.last!))"
}

func shot(_ filter: SCContentFilter, _ width: Int, _ height: Int, children: Bool) async throws
    -> CGImage
{
    let setup = SCStreamConfiguration()
    setup.width = width
    setup.height = height
    setup.showsCursor = false
    if #available(macOS 14.2, *) { setup.includeChildWindows = children }
    setup.ignoreShadowsSingleWindow = true
    return try await SCScreenshotManager.captureImage(contentFilter: filter, configuration: setup)
}

@MainActor func measure() async throws {
    print("ACCESS \(CGPreflightScreenCaptureAccess())")
    let screen = NSScreen.screens[0].frame
    let clock = Clock()
    let own = window(NSRect(x: 100, y: screen.height - 500, width: 400, height: 300), clock, level: .floating)
    let cover = window(NSRect(x: 60, y: screen.height - 380, width: 300, height: 100), Plain(), level: .popUpMenu)
    var others: [NSWindow] = []
    let timer = Timer.scheduledTimer(withTimeInterval: 1.0 / 60, repeats: true) { _ in
        MainActor.assumeIsolated { clock.needsDisplay = true }
    }
    try await Task.sleep(for: .seconds(1))

    var took: [Double] = []
    for _ in 0..<10 {
        let from = now()
        _ = try await SCShareableContent.excludingDesktopWindows(false, onScreenWindowsOnly: false)
        took.append(now() - from)
    }
    print("LIST everything \(spread(took))")
    if #available(macOS 14.4, *) {
        took = []
        var found = 0
        for _ in 0..<10 {
            let from = now()
            let mine = try await SCShareableContent.currentProcess
            took.append(now() - from)
            found = mine.windows.filter { Int($0.windowID) == own.windowNumber }.count
        }
        print("LIST own process \(spread(took)) foundOwnWindow=\(found)")
    }

    let content = try await SCShareableContent.excludingDesktopWindows(false, onScreenWindowsOnly: false)
    let display = content.displays.first { $0.displayID == CGMainDisplayID() } ?? content.displays[0]
    let mine = content.windows.first { Int($0.windowID) == own.windowNumber }!
    let me = content.applications.first { $0.processID == getpid() }!
    let rest = content.applications.filter { $0.processID != getpid() }
    let alone = SCContentFilter(desktopIndependentWindow: mine)
    let placed = SCContentFilter(display: display, including: [mine])
    let whole = SCContentFilter(display: display, including: rest, exceptingWindows: [mine])
    let without = SCContentFilter(display: display, including: rest, exceptingWindows: [])
    let wide = (display.width, display.height)
    let kinds: [(String, SCContentFilter, Int, Int, CGPoint)] = [
        ("alone", alone, 400, 300, CGPoint(x: 0, y: 270)),
        ("placed", placed, wide.0, wide.1, CGPoint(x: 100, y: 470)),
        ("whole", whole, wide.0, wide.1, CGPoint(x: 100, y: 470)),
    ]
    _ = me

    func pictures(_ label: String, _ count: Int, gap: Double) async {
        for (name, filter, width, height, at) in kinds {
            var took: [Double] = []
            var stale: [Double] = []
            var late: [Double] = []
            var failed = 0
            var last: Look?
            for _ in 0..<count {
                let asked = now()
                do {
                    let image = try await shot(filter, width, height, children: false)
                    let arrived = now()
                    took.append(arrived - asked)
                    let seen = look(image, clockAt: at)
                    last = seen
                    if let content = seen.content {
                        stale.append(max(0, asked - content))
                        late.append(max(0, content - asked))
                    }
                } catch {
                    failed += 1
                    if failed == 1 { print("ERROR \(name) \(error)") }
                }
                try? await Task.sleep(for: .seconds(gap))
            }
            print(
                "PICTURE \(label) \(name) took \(spread(took)) | content older than the ask \(spread(stale)) | failed=\(failed) | last \(last.map { "\($0.width)x\($0.height) own=\($0.blue) cover=\(String(format: "%.3f", $0.magentaShare)) black=\(String(format: "%.2f", $0.blackShare))" } ?? "-")"
            )
        }
    }

    await pictures("no-stream", 20, gap: 0.05)

    let output = Output()
    let setup = SCStreamConfiguration()
    setup.width = display.width
    setup.height = display.height
    setup.pixelFormat = kCVPixelFormatType_420YpCbCr8BiPlanarFullRange
    setup.minimumFrameInterval = CMTime(seconds: 1, preferredTimescale: 600)
    setup.queueDepth = 4
    let stream = SCStream(filter: without, configuration: setup, delegate: output)
    try stream.addStreamOutput(output, type: .screen, sampleHandlerQueue: DispatchQueue(label: "pictures"))
    try await stream.startCapture()
    try await Task.sleep(for: .seconds(2))
    await pictures("stream", 20, gap: 0.05)

    func changing(_ label: String) async throws {
        let changes = Changes()
        func loop() -> Task<Void, Never> {
            changes.lock.withLock { changes.stop = false; changes.spans = [] }
            return Task.detached {
                var turn = 0
                while !changes.lock.withLock({ changes.stop }) {
                    let from = now()
                    try? await stream.updateContentFilter(turn % 2 == 0 ? whole : without)
                    let to = now()
                    changes.lock.withLock { changes.spans.append((from, to)) }
                    turn += 1
                }
            }
        }
        var task = loop()
        try await Task.sleep(for: .seconds(6))
        changes.lock.withLock { changes.stop = true }
        await task.value
        print("CHANGE \(label) alone \(spread(changes.spans.map { $0.1 - $0.0 }))")
        task = loop()
        await pictures("changing-\(label)", 25, gap: 0.05)
        changes.lock.withLock { changes.stop = true }
        await task.value
        print("CHANGE \(label) with-pictures \(spread(changes.spans.map { $0.1 - $0.0 }))")
        try await stream.updateContentFilter(without)
    }
    try await changing("quiet")

    for index in 0..<150 {
        others.append(
            window(
                NSRect(x: 600 + (index % 15) * 30, y: 60 + (index / 15) * 40, width: 200, height: 120),
                Plain()))
    }
    let loads = try (0..<16).map { _ in
        let process = Process()
        process.executableURL = URL(fileURLWithPath: "/usr/bin/yes")
        process.standardOutput = FileHandle.nullDevice
        try process.run()
        return process
    }
    try await Task.sleep(for: .seconds(2))
    await pictures("busy", 15, gap: 0.05)
    try await changing("busy")
    loads.forEach { $0.terminate() }
    others.forEach { $0.close() }

    let child = window(NSRect(x: 150, y: screen.height - 450, width: 200, height: 100), Plain(), level: .floating)
    cover.close()
    own.addChildWindow(child, ordered: .above)
    try await Task.sleep(for: .seconds(1))
    for children in [true, false] {
        for (name, filter, width, height, at) in kinds.prefix(2) {
            let image = try await shot(filter, width, height, children: children)
            let seen = look(image, clockAt: at)
            print("CHILD \(name) included=\(children) childShare=\(String(format: "%.3f", seen.magentaShare)) own=\(seen.blue)")
        }
    }
    own.removeChildWindow(child)
    child.close()

    own.orderOut(nil)
    try await Task.sleep(for: .seconds(0.5))
    for (name, filter, width, height, at) in kinds.prefix(2) {
        do {
            let image = try await shot(filter, width, height, children: false)
            print("HIDDEN \(name) own=\(look(image, clockAt: at).blue)")
        } catch { print("HIDDEN \(name) error") }
    }
    own.orderFrontRegardless()
    try await Task.sleep(for: .seconds(0.5))
    for (name, filter, width, height, at) in kinds {
        let image = try await shot(filter, width, height, children: false)
        print("BACK \(name) own=\(look(image, clockAt: at).blue)")
    }

    let from = now()
    if let rep = clock.bitmapImageRepForCachingDisplay(in: clock.bounds) {
        clock.cacheDisplay(in: clock.bounds, to: rep)
        print("DRAWN ITSELF took=\(ms(now() - from)) \(rep.pixelsWide)x\(rep.pixelsHigh)")
    }
    timer.invalidate()
    try await stream.stopCapture()
}

setvbuf(stdout, nil, _IOLBF, 0)
let app = NSApplication.shared
app.setActivationPolicy(.accessory)
Task { @MainActor in
    var code: Int32 = 0
    do { try await measure(); print("MEASURED") } catch { print("FAILED \(error)"); code = 1 }
    exit(code)
}
app.run()
