import AppKit
import ScreenCaptureKit

let start = CACurrentMediaTime()
func now() -> Double { CACurrentMediaTime() - start }

struct Colors {
    var magenta = 0, green = 0, blue = 0, orange = 0, cyan = 0

    init(_ pixels: CVPixelBuffer) {
        CVPixelBufferLockBaseAddress(pixels, .readOnly)
        defer { CVPixelBufferUnlockBaseAddress(pixels, .readOnly) }
        let bytes = CVPixelBufferGetBaseAddress(pixels)!.assumingMemoryBound(to: UInt8.self)
        let row = CVPixelBufferGetBytesPerRow(pixels)
        for y in stride(from: 0, to: CVPixelBufferGetHeight(pixels), by: 4) {
            for x in stride(from: 0, to: CVPixelBufferGetWidth(pixels), by: 4) {
                let at = y * row + x * 4
                switch (bytes[at + 2] / 86, bytes[at + 1] / 86, bytes[at] / 86) {
                case (2, 0, 2): magenta += 1
                case (0, 2, 0): green += 1
                case (0, 0, 2): blue += 1
                case (2, 1, 0): orange += 1
                case (0, 2, 2): cyan += 1
                default: break
                }
            }
        }
    }
}

final class Pictures: NSObject, SCStreamOutput, SCStreamDelegate, @unchecked Sendable {
    let lock = NSLock()
    var all: [(at: Double, colors: Colors)] = []

    func stream(_ stream: SCStream, didOutputSampleBuffer sample: CMSampleBuffer, of type: SCStreamOutputType) {
        guard let info = (CMSampleBufferGetSampleAttachmentsArray(sample, createIfNecessary: false) as? [[SCStreamFrameInfo: Any]])?.first,
            let status = info[.status] as? Int, status == SCFrameStatus.complete.rawValue,
            let pixels = CMSampleBufferGetImageBuffer(sample)
        else { return }
        let colors = Colors(pixels)
        lock.withLock { all.append((now(), colors)) }
    }

    func stream(_ stream: SCStream, didStopWithError error: Error) { print("STOPPED \(error)") }

    func take() -> [(at: Double, colors: Colors)] {
        lock.withLock {
            defer { all = [] }
            return all
        }
    }
}

final class App: @unchecked Sendable {
    let process = Process()
    let input = Pipe()
    let output = Pipe()
    var number = 0

    init(_ path: String, _ words: [String]) throws {
        process.executableURL = URL(fileURLWithPath: path)
        process.arguments = words
        process.standardInput = input
        process.standardOutput = output
        try process.run()
        number = Int(line().split(separator: " ").last ?? "0") ?? 0
    }

    func line() -> String {
        var text = ""
        while !text.hasSuffix("\n") {
            let data = output.fileHandleForReading.readData(ofLength: 1)
            guard !data.isEmpty else { break }
            text += String(decoding: data, as: UTF8.self)
        }
        return text.trimmingCharacters(in: .newlines)
    }

    func tell(_ words: String) { input.fileHandleForWriting.write(Data((words + "\n").utf8)) }
}

func settings(_ display: SCDisplay, children: Bool?) -> SCStreamConfiguration {
    let made = SCStreamConfiguration()
    made.width = display.width
    made.height = display.height
    made.pixelFormat = kCVPixelFormatType_32BGRA
    made.minimumFrameInterval = CMTime(value: 1, timescale: 60)
    made.queueDepth = 6
    made.showsCursor = false
    if let children, #available(macOS 14.2, *) { made.includeChildWindows = children }
    return made
}

func stale() async throws {
    let browser = try App(CommandLine.arguments[1], ["80", "magenta"])
    let other = try App(CommandLine.arguments[2], ["700", "green"])
    defer {
        browser.process.terminate()
        other.process.terminate()
    }
    try await Task.sleep(for: .seconds(2))
    browser.tell("second 0")
    let second = Int(browser.line().split(separator: " ").last ?? "0") ?? 0
    try await Task.sleep(for: .seconds(1))
    let content = try await SCShareableContent.excludingDesktopWindows(false, onScreenWindowsOnly: false)
    let display = content.displays[0]
    let apps = content.applications.filter { app in
        [browser, other].contains { $0.process.processIdentifier == app.processID }
    }
    let left = content.windows.filter { Int($0.windowID) == second }
    print("STALE apps \(apps.count) left out \(left.count)")
    let filter = SCContentFilter(display: display, including: apps, exceptingWindows: left)
    let pictures = Pictures()
    let stream = SCStream(filter: filter, configuration: settings(display, children: nil), delegate: pictures)
    try stream.addStreamOutput(pictures, type: .screen, sampleHandlerQueue: DispatchQueue(label: "pictures"))
    try await stream.startCapture()
    for round in 0..<9 {
        if round == 1 { browser.tell("gone 0") }
        try await Task.sleep(for: .seconds(round < 2 ? 2 : 30))
        let listed = try await SCShareableContent.excludingDesktopWindows(false, onScreenWindowsOnly: false)
            .windows.contains { Int($0.windowID) == second }
        _ = pictures.take()
        browser.tell("separate 0.5")
        try await Task.sleep(for: .seconds(1))
        let seen = pictures.take()
        var shot = "failed"
        do {
            let sample = try await SCScreenshotManager.captureSampleBuffer(
                contentFilter: filter, configuration: settings(display, children: nil))
            shot = CMSampleBufferGetImageBuffer(sample).map {
                let colors = Colors($0)
                return "blue \(colors.blue) orange \(colors.orange) cyan \(colors.cyan)"
            } ?? "empty"
        } catch { shot = "failed \(error)" }
        print("STALE round \(round) listed \(listed) pictures \(seen.count) new window seen in \(seen.filter { $0.colors.magenta > 0 }.count) left-out window seen in \(seen.filter { $0.colors.cyan > 0 }.count) screenshot \(shot)")
    }
    try await stream.stopCapture()
}

func measure() async throws {
    print("ACCESS \(CGPreflightScreenCaptureAccess())")
    let browser = try App(CommandLine.arguments[1], ["80", "magenta"])
    let other = try App(CommandLine.arguments[2], ["700", "green"])
    defer {
        browser.process.terminate()
        other.process.terminate()
    }
    try await Task.sleep(for: .seconds(2))
    var content = try await SCShareableContent.excludingDesktopWindows(false, onScreenWindowsOnly: false)
    let display = content.displays[0]
    func apps(_ who: [App]) -> [SCRunningApplication] {
        content.applications.filter { app in who.contains { $0.process.processIdentifier == app.processID } }
    }
    func windows(_ numbers: [Int]) -> [SCWindow] { content.windows.filter { numbers.contains(Int($0.windowID)) } }
    print("FOUND apps \(apps([browser, other]).map(\.bundleIdentifier)) windows \(windows([browser.number, other.number]).count)")
    let today = SCContentFilter(display: display, including: apps([browser, other]), exceptingWindows: [])
    let named = SCContentFilter(display: display, including: apps([other]), exceptingWindows: windows([browser.number]))
    for (name, filter, children) in [
        ("control", today, nil), ("named-default", named, nil), ("named-true", named, true), ("named-false", named, false),
    ] as [(String, SCContentFilter, Bool?)] {
        let pictures = Pictures()
        let stream = SCStream(filter: filter, configuration: settings(display, children: children), delegate: pictures)
        try stream.addStreamOutput(pictures, type: .screen, sampleHandlerQueue: DispatchQueue(label: "pictures"))
        try await stream.startCapture()
        try await Task.sleep(for: .seconds(1))
        let first = pictures.take().last?.colors
        print("START \(name) blue \(first?.blue ?? -1) orange \(first?.orange ?? -1) magenta \(first?.magenta ?? -1) green \(first?.green ?? -1)")
        for kind in ["separate", "child", "sheet", "popover", "menu"] {
            var magenta = 0, green = 0, total = 0, mostMagenta = 0, mostGreen = 0, magentaRounds = 0, greenRounds = 0
            for _ in 0..<12 {
                _ = pictures.take()
                let open = Double.random(in: 0.2...0.9)
                browser.tell("\(kind) \(open)")
                other.tell("\(kind) \(open)")
                try await Task.sleep(for: .seconds(open + 0.6))
                let seen = pictures.take()
                total += seen.count
                magenta += seen.filter { $0.colors.magenta > 0 }.count
                green += seen.filter { $0.colors.green > 0 }.count
                magentaRounds += seen.contains { $0.colors.magenta > 0 } ? 1 : 0
                greenRounds += seen.contains { $0.colors.green > 0 } ? 1 : 0
                mostMagenta = max(mostMagenta, seen.map(\.colors.magenta).max() ?? 0)
                mostGreen = max(mostGreen, seen.map(\.colors.green).max() ?? 0)
            }
            print("CASE \(name) \(kind) pictures \(total) unlisted app: \(magenta) pictures in \(magentaRounds) of 12, most \(mostMagenta); listed app: \(green) in \(greenRounds) of 12, most \(mostGreen)")
        }
        try await stream.stopCapture()
    }

    browser.tell("second 0")
    let second = Int(browser.line().split(separator: " ").last ?? "0") ?? 0
    try await Task.sleep(for: .seconds(1))
    content = try await SCShareableContent.excludingDesktopWindows(false, onScreenWindowsOnly: false)
    let one = SCContentFilter(display: display, including: apps([other]), exceptingWindows: windows([browser.number]))
    let both = SCContentFilter(display: display, including: apps([other]), exceptingWindows: windows([browser.number, second]))
    let pictures = Pictures()
    let stream = SCStream(filter: one, configuration: settings(display, children: nil), delegate: pictures)
    try stream.addStreamOutput(pictures, type: .screen, sampleHandlerQueue: DispatchQueue(label: "pictures"))
    try await stream.startCapture()
    try await Task.sleep(for: .seconds(1))
    for round in 0..<40 {
        let shows = round % 2 == 0
        let filter = shows ? both : one
        _ = pictures.take()
        let began = now()
        async let changed: Double = {
            try await stream.updateContentFilter(filter)
            return now() - began
        }()
        async let shot: (Double, Bool) = {
            let sample = try await SCScreenshotManager.captureSampleBuffer(
                contentFilter: filter, configuration: settings(display, children: nil))
            let took = now() - began
            let cyan = CMSampleBufferGetImageBuffer(sample).map { Colors($0).cyan } ?? -1
            return (took, (cyan > 0) == shows)
        }()
        let (took, picture) = try await (changed, shot)
        try await Task.sleep(for: .seconds(0.8))
        let seen = pictures.take()
        let new = seen.first { ($0.colors.cyan > 0) == shows }.map { $0.at - began }
        print("CHANGE \(shows ? "show" : "hide") confirmed \(Int(took * 1000)) ms, screenshot \(Int(picture.0 * 1000)) ms right \(picture.1), first stream picture \(new.map { String(Int($0 * 1000)) } ?? "none")")
    }
    try await stream.stopCapture()
}

setvbuf(stdout, nil, _IOLBF, 0)
let app = NSApplication.shared
app.setActivationPolicy(.accessory)
Task {
    do {
        if CommandLine.arguments.contains("stale") { try await stale() } else { try await measure() }
        print("MEASURED")
        exit(0)
    } catch {
        print("FAILED \(error)")
        exit(1)
    }
}
app.run()
