import AppKit
import CoreMedia
import CoreVideo
import CryptoKit
import ScreenCaptureKit

guard ProcessInfo.processInfo.environment["RECALL_CLOUD_JOB"] == "1" else {
    print("REFUSED: cloud Macs only")
    exit(64)
}

struct Luma {
    let width: Int
    let height: Int
    let bytes: [UInt8]

    init?(_ buffer: CVPixelBuffer) {
        CVPixelBufferLockBaseAddress(buffer, .readOnly)
        defer { CVPixelBufferUnlockBaseAddress(buffer, .readOnly) }
        guard let base = CVPixelBufferGetBaseAddressOfPlane(buffer, 0),
            let chroma = CVPixelBufferGetBaseAddressOfPlane(buffer, 1)
        else { return nil }
        width = CVPixelBufferGetWidthOfPlane(buffer, 0)
        height = CVPixelBufferGetHeightOfPlane(buffer, 0)
        var all: [UInt8] = []
        for (plane, start, rowBytes) in [(0, base, width), (1, chroma, width)] {
            let stride = CVPixelBufferGetBytesPerRowOfPlane(buffer, plane)
            for row in 0..<CVPixelBufferGetHeightOfPlane(buffer, plane) {
                let line = start.advanced(by: row * stride).assumingMemoryBound(to: UInt8.self)
                all.append(contentsOf: UnsafeBufferPointer(start: line, count: rowBytes))
            }
        }
        bytes = all
    }

    func difference(from other: Luma) -> (count: Int, largest: Int) {
        guard bytes.count == other.bytes.count else { return (-1, -1) }
        var count = 0
        var largest = 0
        for index in bytes.indices {
            let gap = abs(Int(bytes[index]) - Int(other.bytes[index]))
            if gap > 2 { count += 1 }
            largest = max(largest, gap)
        }
        return (count, largest)
    }
}

final class Watcher: NSObject, SCStreamOutput, @unchecked Sendable {
    let queue = DispatchQueue(label: "probe.frames")
    let started = Date()
    var filter: SCContentFilter
    let configuration: SCStreamConfiguration
    var last: Luma?
    var lastAt = 0.0
    var changedAt = -10.0
    var changeName = "none"
    var phase = ""
    var compares = false
    var statuses: [String: Int] = [:]
    var gaps: [Double] = []
    var lastReport = 0.0
    var wrong = 0
    var checked = 0
    var racing = 0
    var unseen: [String: Double] = [:]

    init(filter: SCContentFilter, configuration: SCStreamConfiguration) {
        self.filter = filter
        self.configuration = configuration
    }

    var clock: Double { Date().timeIntervalSince(started) }

    func begin(_ name: String, compares: Bool) {
        queue.sync {
            finish()
            phase = name
            self.compares = compares
            statuses = [:]
            gaps = []
            wrong = 0
            checked = 0
            racing = 0
            unseen = [:]
        }
    }

    func finish() {
        guard !phase.isEmpty else { return }
        let sorted = gaps.sorted()
        let longest = sorted.last ?? 0
        let middle = sorted.isEmpty ? 0 : sorted[sorted.count / 2]
        print(
            "PHASE \(phase) statuses \(statuses.sorted { $0.key < $1.key }) "
                + String(format: "gap_mid %.3f gap_max %.3f ", middle, longest)
                + "checked \(checked) wrong \(wrong) racing \(racing) "
                + "changes_never_reported \(unseen.keys.sorted())"
        )
        fflush(stdout)
    }

    func noteChange(_ name: String) {
        queue.sync {
            changedAt = clock
            changeName = name
            unseen[name] = clock
        }
    }

    func stream(
        _ stream: SCStream,
        didOutputSampleBuffer sample: CMSampleBuffer,
        of type: SCStreamOutputType
    ) {
        guard type == .screen else { return }
        let now = clock
        let info =
            (CMSampleBufferGetSampleAttachmentsArray(sample, createIfNecessary: false)
            as? [[SCStreamFrameInfo: Any]])?.first
        let raw = info?[.status] as? Int
        let status = raw.flatMap(SCFrameStatus.init(rawValue:))
        let name: String
        switch status {
        case .complete: name = "complete"
        case .idle: name = "idle"
        case .blank: name = "blank"
        case .suspended: name = "suspended"
        case .started: name = "started"
        case .stopped: name = "stopped"
        default: name = "none"
        }
        statuses[name, default: 0] += 1
        if lastReport > 0 { gaps.append(now - lastReport) }
        lastReport = now
        let shown = (info?[.displayTime] as? UInt64).map {
            now - Double(mach_absolute_time() &- $0) * Self.tick
        }
        if name == "complete", let buffer = CMSampleBufferGetImageBuffer(sample) {
            let picture = Luma(buffer)
            let changed = picture.flatMap { new in last.map { new.difference(from: $0).count } }
            last = picture
            lastAt = now
            let late = unseen.filter { $0.value <= (shown ?? now) }
            for (change, at) in late {
                print(String(format: "SEEN %@ after %.3f", change, now - at))
                unseen[change] = nil
            }
            print(
                String(
                    format: "%@ %.3f complete shown %.3f changed %d", phase, now, shown ?? -1,
                    changed ?? -1
                )
            )
        } else if name == "idle" {
            print(String(format: "%@ %.3f idle shown %.3f", phase, now, shown ?? -1))
            if compares, let base = last { compare(base, from: lastAt, idleAt: now) }
        } else {
            print(String(format: "%@ %.3f %@", phase, now, name))
        }
    }

    private func compare(_ base: Luma, from baseAt: Double, idleAt: Double) {
        let named = phase
        SCScreenshotManager.captureSampleBuffer(
            contentFilter: filter,
            configuration: configuration
        ) { [weak self] sample, error in
            nonisolated(unsafe) let sample = sample
            self?.queue.async {
                guard let self, self.phase == named else { return }
                guard error == nil, let buffer = sample.flatMap(CMSampleBufferGetImageBuffer),
                    let real = Luma(buffer)
                else {
                    print("SHOT failed \(String(describing: error))")
                    return
                }
                let (count, largest) = real.difference(from: base)
                self.checked += 1
                guard count != 0 else { return }
                let age = idleAt - self.changedAt
                let race = self.changedAt > idleAt - 0.02
                if race { self.racing += 1 } else { self.wrong += 1 }
                print(
                    String(
                        format: "%@ %@ idle %.3f base %.3f pixels %d largest %d last_change %@ %.3f before",
                        race ? "RACE" : "WRONG", named, idleAt, baseAt, count, largest,
                        self.changeName, age
                    )
                )
            }
        }
    }

    static let tick: Double = {
        var base = mach_timebase_info_data_t()
        mach_timebase_info(&base)
        return Double(base.numer) / Double(base.denom) / 1e9
    }()
}

@MainActor
func window(_ frame: NSRect, _ color: NSColor, _ text: String) -> (NSWindow, NSTextField) {
    let made = NSWindow(contentRect: frame, styleMask: [.titled], backing: .buffered, defer: false)
    made.title = text
    made.backgroundColor = color
    made.isReleasedWhenClosed = false
    let label = NSTextField(labelWithString: text)
    label.font = .systemFont(ofSize: 24)
    label.frame = NSRect(x: 20, y: 20, width: 400, height: 40)
    made.contentView?.addSubview(label)
    made.orderFrontRegardless()
    return (made, label)
}

func wait(_ seconds: Double) async {
    try? await Task.sleep(for: .milliseconds(Int(seconds * 1_000)))
}

@MainActor
func run() async throws {
    setvbuf(stdout, nil, _IOLBF, 0)
    print("macOS \(ProcessInfo.processInfo.operatingSystemVersionString)")
    let (_, label) = window(NSRect(x: 100, y: 200, width: 500, height: 300), .white, "Notes")
    let (secret, _) = window(NSRect(x: 650, y: 200, width: 400, height: 300), .red, "Second")
    await wait(3)
    let content = try await SCShareableContent.excludingDesktopWindows(
        false,
        onScreenWindowsOnly: true
    )
    guard let display = content.displays.first else { throw CocoaError(.featureUnsupported) }
    let whole = SCContentFilter(display: display, excludingWindows: [])
    let second = content.windows.filter { $0.windowID == CGWindowID(secret.windowNumber) }
    let without = SCContentFilter(display: display, excludingWindows: second)
    print("displays \(content.displays.count) second_window_found \(second.count)")
    func made() -> SCStreamConfiguration {
        let made = SCStreamConfiguration()
        made.width = display.width / 2 * 2
        made.height = display.height / 2 * 2
        made.pixelFormat = kCVPixelFormatType_420YpCbCr8BiPlanarVideoRange
        made.minimumFrameInterval = CMTime(seconds: 1, preferredTimescale: 600)
        made.showsCursor = true
        made.queueDepth = 4
        return made
    }
    let watcher = Watcher(filter: whole, configuration: made())
    let stream = SCStream(filter: whole, configuration: made(), delegate: nil)
    try stream.addStreamOutput(watcher, type: .screen, sampleHandlerQueue: watcher.queue)
    let only = CommandLine.arguments.dropFirst().first ?? "still"
    watcher.begin("warm", compares: false)
    try await stream.startCapture()
    await wait(4)

    if only == "still" {
        watcher.begin("still", compares: false)
        await wait(25)
        watcher.begin("still-checked", compares: true)
        await wait(25)
    }

    if only == "text" {
        watcher.begin("text", compares: true)
        for step in 0..<24 {
            watcher.noteChange("text \(step)")
            label.stringValue = "Notes \(step)"
            label.displayIfNeeded()
            CATransaction.flush()
            await wait(2 + Double(step % 12) * 0.13)
        }
    }

    if only == "double" {
        watcher.begin("double", compares: true)
        for step in 0..<16 {
            watcher.noteChange("first \(step)")
            label.stringValue = "Double \(step) a"
            label.displayIfNeeded()
            CATransaction.flush()
            await wait(0.05 + Double(step) * 0.06)
            watcher.noteChange("second \(step)")
            label.stringValue = "Double \(step) b"
            label.displayIfNeeded()
            CATransaction.flush()
            await wait(3)
        }
    }

    if only == "pointer" {
        watcher.begin("pointer", compares: true)
        for step in 0..<16 {
            watcher.noteChange("pointer \(step)")
            CGWarpMouseCursorPosition(CGPoint(x: 200 + step * 25, y: 300))
            await wait(2 + Double(step % 8) * 0.17)
        }
    }

    if only == "window" {
        watcher.begin("window", compares: true)
        for step in 0..<12 {
            watcher.noteChange("window \(step)")
            if step.isMultiple(of: 2) {
                secret.orderOut(nil)
            } else {
                secret.orderFrontRegardless()
            }
            CATransaction.flush()
            await wait(2 + Double(step % 6) * 0.23)
        }
    }

    if only == "filter" {
        watcher.begin("filter", compares: true)
        for step in 0..<12 {
            let next = step.isMultiple(of: 2) ? without : whole
            try await stream.updateContentFilter(next)
            watcher.queue.sync { watcher.filter = next }
            watcher.noteChange("filter \(step)")
            await wait(3 + Double(step % 6) * 0.19)
        }
    }

    if only == "leftout" {
        watcher.begin("left-out-window-changes", compares: true)
        try await stream.updateContentFilter(without)
        watcher.queue.sync { watcher.filter = without }
        await wait(3)
        for step in 0..<8 {
            secret.backgroundColor = step.isMultiple(of: 2) ? .blue : .red
            CATransaction.flush()
            await wait(2.3)
        }
    }

    if only == "leftout" {
        watcher.begin("same-configuration", compares: true)
        for _ in 0..<5 {
            try await stream.updateConfiguration(made())
            await wait(3)
        }
    }

    watcher.queue.sync { watcher.finish() }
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
