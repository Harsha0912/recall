import AppKit
import ScreenCaptureKit
import Vision

setvbuf(stdout, nil, _IOLBF, 0)
let how = CommandLine.arguments[1]
func finish(_ words: String) -> Never {
    let owners = (CGWindowListCopyWindowInfo([.optionOnScreenOnly], kCGNullWindowID) as? [[String: Any]] ?? [])
        .filter { ($0[kCGWindowLayer as String] as? Int ?? 0) >= 0 }
        .compactMap { $0[kCGWindowOwnerName as String] as? String }
    print("PROBE \(how) windows on screen: \(Set(owners).sorted().joined(separator: ", "))")
    print("PROBE \(how) RESULT \(words)")
    exit(0)
}

func hasQuestion() -> Bool {
    (CGWindowListCopyWindowInfo([.optionOnScreenOnly], kCGNullWindowID) as? [[String: Any]] ?? [])
        .contains { $0[kCGWindowOwnerName as String] as? String == "UserNotificationCenter" }
}

@MainActor func readQuestion() async {
    guard let content = try? await SCShareableContent.excludingDesktopWindows(false, onScreenWindowsOnly: true) else { return }
    for window in content.windows where window.owningApplication?.applicationName == "UserNotificationCenter" {
        let settings = SCStreamConfiguration()
        settings.width = Int(window.frame.width) * 2
        settings.height = Int(window.frame.height) * 2
        let picture = try? await SCScreenshotManager.captureImage(contentFilter: SCContentFilter(desktopIndependentWindow: window), configuration: settings)
        print("PROBE \(how) QUESTION \(window.frame) says: \(picture.map(words) ?? "unreadable")")
    }
}

final class Receiver: NSObject, SCStreamOutput, SCStreamDelegate, @unchecked Sendable {
    var frames = 0
    var last: CGImage?
    func stream(_ stream: SCStream, didOutputSampleBuffer buffer: CMSampleBuffer, of type: SCStreamOutputType) {
        guard let pixels = buffer.imageBuffer else { return }
        let picture = CIImage(cvPixelBuffer: pixels)
        frames += 1
        last = CIContext().createCGImage(picture, from: picture.extent)
    }
    func stream(_ stream: SCStream, didStopWithError error: Error) {
        print("PROBE \(how) stream stopped \(error)")
    }
}

func words(in picture: CGImage) -> String {
    let request = VNRecognizeTextRequest()
    try? VNImageRequestHandler(cgImage: picture).perform([request])
    return (request.results ?? []).compactMap { $0.topCandidates(1).first?.string }.joined(separator: " ")
}

print("PROBE \(how) process \(getpid()) parent \(getppid()) session \(getsid(0)) screen permission \(CGPreflightScreenCaptureAccess()) accessibility \(AXIsProcessTrusted()) posting \(CGPreflightPostEventAccess())")
guard CGPreflightScreenCaptureAccess() else { finish("NO screen permission, nothing recorded, nobody asked") }

if hasQuestion() {
    print("PROBE \(how) a question was there before this program recorded anything")
}
let app = NSApplication.shared
app.setActivationPolicy(.regular)
let window = NSWindow(contentRect: NSRect(x: 200, y: 200, width: 700, height: 300), styleMask: [.titled], backing: .buffered, defer: false)
window.title = "Trial \(how)"
let label = NSTextField(labelWithString: "COPPER LANTERN \(how.uppercased())")
label.font = .boldSystemFont(ofSize: 40)
label.frame = NSRect(x: 20, y: 120, width: 660, height: 60)
window.contentView?.addSubview(label)
window.level = .floating
window.makeKeyAndOrderFront(nil)
app.activate(ignoringOtherApps: true)
let receiver = Receiver()
Task { @MainActor in
    try? await Task.sleep(for: .seconds(2))
    do {
        let content = try await SCShareableContent.excludingDesktopWindows(false, onScreenWindowsOnly: true)
        guard let display = content.displays.first,
            let own = content.windows.first(where: { $0.windowID == CGWindowID(window.windowNumber) })
        else { finish("NO window or display found") }
        for (name, filter) in [
            ("window", SCContentFilter(desktopIndependentWindow: own)),
            ("screen", SCContentFilter(display: display, excludingApplications: [], exceptingWindows: [])),
        ] {
            receiver.frames = 0
            receiver.last = nil
            let settings = SCStreamConfiguration()
            settings.width = name == "window" ? 1400 : display.width
            settings.height = name == "window" ? 660 : display.height
            let stream = SCStream(filter: filter, configuration: settings, delegate: receiver)
            try stream.addStreamOutput(receiver, type: .screen, sampleHandlerQueue: .main)
            try await stream.startCapture()
            try await Task.sleep(for: .seconds(3))
            try await stream.stopCapture()
            let read = receiver.last.map(words) ?? ""
            print("PROBE \(how) \(name) question on screen \(hasQuestion())")
            print("PROBE \(how) \(name) pictures \(receiver.frames) shows the window \(read.contains("COPPER LANTERN"))")
        }
        await readQuestion()
        finish("recorded")
    } catch {
        finish("NO, failed: \(error)")
    }
}
Task { @MainActor in
    try? await Task.sleep(for: .seconds(35))
    await readQuestion()
    finish("NO, still waiting after 40 seconds")
}
app.run()
