import AppKit
import CoreMedia
import ScreenCaptureKit

guard ProcessInfo.processInfo.environment["RECALL_CLOUD_JOB"] == "1" else {
    print("Only for cloud Macs. Nothing was opened.")
    exit(3)
}

final class Look: NSObject, SCStreamOutput, @unchecked Sendable {
    let lock = NSLock()
    var label = ""
    var seen: [String: Int] = [:]
    var last: [String: String] = [:]

    func stream(_ stream: SCStream, didOutputSampleBuffer buffer: CMSampleBuffer, of type: SCStreamOutputType) {
        guard type == .screen else { return }
        let info = (CMSampleBufferGetSampleAttachmentsArray(buffer, createIfNecessary: false) as? [[SCStreamFrameInfo: Any]])?.first
        let status = info?[.status] as? Int ?? -1
        var light = "no picture"
        if let pixels = CMSampleBufferGetImageBuffer(buffer) {
            CVPixelBufferLockBaseAddress(pixels, .readOnly)
            defer { CVPixelBufferUnlockBaseAddress(pixels, .readOnly) }
            if let base = CVPixelBufferGetBaseAddressOfPlane(pixels, 0) {
                let (wide, high, row) = (CVPixelBufferGetWidthOfPlane(pixels, 0), CVPixelBufferGetHeightOfPlane(pixels, 0), CVPixelBufferGetBytesPerRowOfPlane(pixels, 0))
                let bytes = base.assumingMemoryBound(to: UInt8.self)
                var (sum, most, bright, count) = (0, 0, 0, 0)
                for y in stride(from: 0, to: high, by: 4) {
                    for x in stride(from: 0, to: wide, by: 4) {
                        let value = Int(bytes[y * row + x])
                        sum += value
                        most = max(most, value)
                        bright += value > 40 ? 1 : 0
                        count += 1
                    }
                }
                light = "average \(sum / max(count, 1)) brightest \(most) bright share \(bright * 1000 / max(count, 1))/1000"
            }
        }
        lock.withLock {
            seen["\(label) status \(status)", default: 0] += 1
            last["\(label) status \(status)"] = light
        }
    }
}

let content = try await SCShareableContent.excludingDesktopWindows(false, onScreenWindowsOnly: false)
guard let display = content.displays.first else { exit(4) }
let visible = Set(content.windows.filter { $0.isOnScreen && $0.frame.width >= 100 && $0.frame.height >= 100 }.compactMap { $0.owningApplication?.processID })
let hidden = content.applications.filter { !visible.contains($0.processID) }
let safari = content.applications.filter { $0.bundleIdentifier == "com.apple.Safari" }
print("BARE apps \(content.applications.count) without a window on screen \(hidden.count) safari \(safari.count)")
let cases: [(String, [SCRunningApplication])] = [
    ("everything", content.applications),
    ("four hidden apps", Array(hidden.prefix(4))),
    ("nothing", []),
    ("all but safari", content.applications.filter { $0.bundleIdentifier != "com.apple.Safari" }),
    ("everything again", content.applications),
]
let look = Look()
let configuration = SCStreamConfiguration()
configuration.width = 1280
configuration.height = 800
configuration.pixelFormat = kCVPixelFormatType_420YpCbCr8BiPlanarVideoRange
configuration.minimumFrameInterval = CMTime(value: 1, timescale: 5)
func filter(_ apps: [SCRunningApplication]) -> SCContentFilter {
    SCContentFilter(display: display, including: apps, exceptingWindows: [])
}
let stream = SCStream(filter: filter(cases[0].1), configuration: configuration, delegate: nil)
try stream.addStreamOutput(look, type: .screen, sampleHandlerQueue: DispatchQueue(label: "look"))
look.lock.withLock { look.label = "0 everything" }
try await stream.startCapture()
try await Task.sleep(for: .seconds(3))
for (index, one) in cases.enumerated().dropFirst() {
    try await stream.updateContentFilter(filter(one.1))
    look.lock.withLock { look.label = "\(index) \(one.0)" }
    try await Task.sleep(for: .seconds(3))
}
try await stream.stopCapture()
for key in look.seen.keys.sorted() { print("BARE \(key) frames \(look.seen[key] ?? 0) last \(look.last[key] ?? "")") }
