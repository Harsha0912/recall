import AppKit
import CoreMedia
import CoreVideo
import ScreenCaptureKit

guard ProcessInfo.processInfo.environment["RECALL_CLOUD_JOB"] == "1" else {
    print("REFUSED: cloud Macs only")
    exit(64)
}

let modes = ["none", "shot", "same-config", "toggled-config", "same-filter", "toggled-fast"]
let mode = CommandLine.arguments.dropFirst().first ?? ""
guard modes.contains(mode) else { exit(65) }

func machNow() -> Double {
    var base = mach_timebase_info_data_t()
    mach_timebase_info(&base)
    return Double(mach_absolute_time()) * Double(base.numer) / Double(base.denom) / 1e9
}

struct Picture {
    var arrived: Double
    var shown: Double
    var isWhite: Bool
}

final class Pictures: NSObject, SCStreamOutput, @unchecked Sendable {
    let queue = DispatchQueue(label: "probe.fresh")
    let spot: CGPoint
    private var all: [Picture] = []
    private var idle = 0

    init(spot: CGPoint) { self.spot = spot }

    func read(_ buffer: CVPixelBuffer) -> Bool {
        CVPixelBufferLockBaseAddress(buffer, .readOnly)
        defer { CVPixelBufferUnlockBaseAddress(buffer, .readOnly) }
        guard let base = CVPixelBufferGetBaseAddressOfPlane(buffer, 0) else { return false }
        let at = Int(spot.y) * CVPixelBufferGetBytesPerRowOfPlane(buffer, 0) + Int(spot.x)
        return base.advanced(by: at).load(as: UInt8.self) > 128
    }

    func stream(
        _ stream: SCStream,
        didOutputSampleBuffer sample: CMSampleBuffer,
        of type: SCStreamOutputType
    ) {
        let info =
            (CMSampleBufferGetSampleAttachmentsArray(sample, createIfNecessary: false)
            as? [[SCStreamFrameInfo: Any]])?.first
        guard info?[.status] as? Int == SCFrameStatus.complete.rawValue,
            let buffer = CMSampleBufferGetImageBuffer(sample)
        else {
            idle += 1
            return
        }
        add(buffer, shown: info?[.displayTime] as? UInt64)
    }

    func add(_ buffer: CVPixelBuffer, shown: UInt64?) {
        var base = mach_timebase_info_data_t()
        mach_timebase_info(&base)
        let time = shown.map { Double($0) * Double(base.numer) / Double(base.denom) / 1e9 } ?? 0
        all.append(Picture(arrived: machNow(), shown: time, isWhite: read(buffer)))
    }

    func first(after time: Double) -> Picture? {
        queue.sync { all.first { $0.arrived > time } }
    }

    func take() -> (pictures: Int, idle: Int) {
        queue.sync {
            defer {
                all = []
                idle = 0
            }
            return (all.count, idle)
        }
    }
}

func cpu() -> [String: Double] {
    let task = Process()
    task.executableURL = URL(fileURLWithPath: "/bin/ps")
    task.arguments = ["-axo", "time=,comm="]
    let pipe = Pipe()
    task.standardOutput = pipe
    try? task.run()
    let data = pipe.fileHandleForReading.readDataToEndOfFile()
    task.waitUntilExit()
    var found: [String: Double] = [:]
    for line in String(decoding: data, as: UTF8.self).split(separator: "\n") {
        let parts = line.split(separator: " ", maxSplits: 1, omittingEmptySubsequences: true)
        guard parts.count == 2 else { continue }
        let name = URL(fileURLWithPath: String(parts[1])).lastPathComponent
        guard ["replayd", "WindowServer", "probe"].contains(name) else { continue }
        found[name, default: 0] += parts[0].split(separator: ":")
            .reduce(0) { $0 * 60 + (Double($1) ?? 0) }
    }
    return found
}

@MainActor
func run() async throws {
    setvbuf(stdout, nil, _IOLBF, 0)
    print("macOS \(ProcessInfo.processInfo.operatingSystemVersionString)")
    let window = NSWindow(
        contentRect: NSRect(x: 100, y: 200, width: 500, height: 300),
        styleMask: [.titled],
        backing: .buffered,
        defer: false
    )
    window.backgroundColor = .black
    window.orderFrontRegardless()
    try await Task.sleep(for: .seconds(2))
    let content = try await SCShareableContent.excludingDesktopWindows(
        false,
        onScreenWindowsOnly: true
    )
    guard let display = content.displays.first else { throw CocoaError(.featureUnsupported) }
    func filter() -> SCContentFilter { SCContentFilter(display: display, excludingWindows: []) }
    func configuration(_ interval: Double) -> SCStreamConfiguration {
        let made = SCStreamConfiguration()
        made.width = display.width / 2 * 2
        made.height = display.height / 2 * 2
        made.pixelFormat = kCVPixelFormatType_420YpCbCr8BiPlanarVideoRange
        made.minimumFrameInterval = CMTime(seconds: interval, preferredTimescale: 600)
        made.showsCursor = true
        made.queueDepth = 4
        return made
    }
    let interval = mode == "toggled-fast" ? 0.25 : 1.0
    let pictures = Pictures(spot: CGPoint(x: 350, y: display.height - 350))
    let stream = SCStream(filter: filter(), configuration: configuration(interval), delegate: nil)
    try stream.addStreamOutput(pictures, type: .screen, sampleHandlerQueue: pictures.queue)
    try await stream.startCapture()
    try await Task.sleep(for: .seconds(4))

    var flip = false
    var isWhite = false
    for changing in [false, true] {
        _ = pictures.take()
        let before = cpu()
        let began = machNow()
        var delays: [Double] = []
        var missing = 0
        var stale = 0
        var oldTime = 0
        var requestFailed = 0
        for step in 0..<20 {
            let due = began + Double(step)
            try await Task.sleep(for: .seconds(max(0, due - machNow())))
            if changing {
                isWhite.toggle()
                window.backgroundColor = isWhite ? .white : .black
                window.displayIfNeeded()
                CATransaction.flush()
                try await Task.sleep(for: .milliseconds(60))
            }
            let asked = machNow()
            flip.toggle()
            do {
                switch mode {
                case "same-config":
                    try await stream.updateConfiguration(configuration(interval))
                case "toggled-config", "toggled-fast":
                    let next = configuration(flip ? interval * 0.99 : interval)
                    try await stream.updateConfiguration(next)
                case "same-filter":
                    try await stream.updateContentFilter(filter())
                case "shot":
                    let sample = try await SCScreenshotManager.captureSampleBuffer(
                        contentFilter: filter(),
                        configuration: configuration(interval)
                    )
                    if let buffer = CMSampleBufferGetImageBuffer(sample) {
                        nonisolated(unsafe) let buffer = buffer
                        pictures.queue.sync { pictures.add(buffer, shown: nil) }
                    }
                default: break
                }
            } catch {
                requestFailed += 1
            }
            var found: Picture?
            while found == nil, machNow() < due + 0.95 {
                found = pictures.first(after: asked)
                if found == nil { try await Task.sleep(for: .milliseconds(5)) }
            }
            guard let found else {
                missing += 1
                continue
            }
            delays.append(found.arrived - asked)
            if found.isWhite != isWhite { stale += 1 }
            if found.shown > 0, found.shown < asked { oldTime += 1 }
        }
        let seconds = machNow() - began
        let after = cpu()
        let counts = pictures.take()
        let sorted = delays.sorted()
        let used = after.map { name, time in
            String(format: "%@ %.1f%%", name, (time - (before[name] ?? 0)) / seconds * 100)
        }.sorted()
        print(
            "RESULT \(mode) \(changing ? "changing" : "still") asked 20 got \(delays.count) "
                + "missing \(missing) stale \(stale) shown_before_asked \(oldTime) "
                + "failed \(requestFailed) "
                + String(
                    format: "delay_mid %.3f delay_max %.3f ",
                    sorted.isEmpty ? -1 : sorted[sorted.count / 2], sorted.last ?? -1
                )
                + "pictures \(counts.pictures) idle \(counts.idle) cpu \(used)"
        )
    }
    try await stream.stopCapture()
    print("PROBE DONE")
}

let app = NSApplication.shared
app.setActivationPolicy(.accessory)
Task { @MainActor in
    do {
        try await run()
        exit(0)
    } catch {
        print("PROBE FAILED \(error)")
        exit(1)
    }
}
app.run()
