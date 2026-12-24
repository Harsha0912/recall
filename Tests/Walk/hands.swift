import AVFoundation
import AppKit
import ApplicationServices
import CoreAudio
import IOKit.pwr_mgt
import ScreenCaptureKit
import WebKit

setbuf(stdout, nil)
guard ProcessInfo.processInfo.environment["RECALL_CLOUD_JOB"] == "1" else { print("Only for cloud Macs."); exit(3) }
let args = CommandLine.arguments

func number(_ object: AudioObjectID, _ selector: AudioObjectPropertySelector) -> UInt32 {
    var address = AudioObjectPropertyAddress(mSelector: selector, mScope: kAudioObjectPropertyScopeGlobal, mElement: kAudioObjectPropertyElementMain)
    var value: UInt32 = 0, size: UInt32 = 4
    return AudioObjectGetPropertyData(object, &address, 0, nil, &size, &value) == noErr ? value : 99
}

func bundle(_ object: AudioObjectID) -> String {
    var address = AudioObjectPropertyAddress(mSelector: kAudioProcessPropertyBundleID, mScope: kAudioObjectPropertyScopeGlobal, mElement: kAudioObjectPropertyElementMain)
    var value: Unmanaged<CFString>?
    var size = UInt32(MemoryLayout<Unmanaged<CFString>?>.size)
    guard AudioObjectGetPropertyData(object, &address, 0, nil, &size, &value) == noErr else { return "unreadable" }
    return value?.takeRetainedValue() as String? ?? "none"
}

func users() -> [String] {
    var address = AudioObjectPropertyAddress(mSelector: kAudioHardwarePropertyProcessObjectList, mScope: kAudioObjectPropertyScopeGlobal, mElement: kAudioObjectPropertyElementMain)
    var size: UInt32 = 0
    let system = AudioObjectID(kAudioObjectSystemObject)
    guard AudioObjectGetPropertyDataSize(system, &address, 0, nil, &size) == noErr, size > 0 else { return [] }
    var list = [AudioObjectID](repeating: 0, count: Int(size) / 4)
    guard AudioObjectGetPropertyData(system, &address, 0, nil, &size, &list) == noErr else { return ["LIST FAILED"] }
    return list.compactMap { object in
        let input = number(object, kAudioProcessPropertyIsRunningInput), output = number(object, kAudioProcessPropertyIsRunningOutput)
        guard input > 0 || output > 0 else { return nil }
        let pid = Int32(bitPattern: number(object, kAudioProcessPropertyPID))
        var path = [CChar](repeating: 0, count: 4096)
        proc_pidpath(pid, &path, 4096)
        return "\(bundle(object)) in\(input) out\(output) \(String(cString: path).split(separator: "/").suffix(2).joined(separator: "/"))"
    }.sorted()
}

func value(_ element: AXUIElement, _ name: String) -> CFTypeRef? {
    var found: CFTypeRef?
    return AXUIElementCopyAttributeValue(element, name as CFString, &found) == .success ? found : nil
}

final class Call: NSObject, NSApplicationDelegate, AVAudioPlayerDelegate {
    let kind: String, voices: [URL]
    var window: NSWindow?, web: WKWebView?, player: AVAudioPlayer?, reader: AudioDeviceIOProcID?, silence: AudioDeviceIOProcID?, helper: Process?
    var held = IOPMAssertionID(0), turn = 0

    init(_ kind: String, _ folder: String) {
        self.kind = kind
        voices = try! FileManager.default.contentsOfDirectory(at: URL(fileURLWithPath: folder), includingPropertiesForKeys: nil).filter { $0.pathExtension == "aiff" }.sorted { $0.path < $1.path }
    }

    func applicationDidFinishLaunching(_ notification: Notification) {
        let window = NSWindow(contentRect: NSRect(x: 80, y: 80, width: 700, height: 420), styleMask: [.titled], backing: .buffered, defer: false)
        window.title = "Made-up call"
        if kind.hasPrefix("meet") {
            window.title = "Meet - abc-defg-hij"
            let web = WKWebView(frame: window.contentView!.bounds)
            web.loadHTMLString("<!doctype html><title>Meet - abc-defg-hij</title><h1>Made-up call</h1><button aria-label='Leave call'>Leave</button>", baseURL: URL(string: "https://meet.google.com/abc-defg-hij"))
            window.contentView!.addSubview(web)
            self.web = web
            if kind == "meetbar" {
                window.setAccessibilityDocument("https://meet.google.com/abc-defg-hij")
                let bar = NSTextField(string: "meet.google.com/abc-defg-hij")
                bar.setAccessibilityLabel("Address and search bar")
                bar.frame = NSRect(x: 0, y: 396, width: 700, height: 24)
                web.frame.size.height -= 26
                window.contentView!.addSubview(bar)
            }
        }
        window.makeKeyAndOrderFront(nil)
        NSApplication.shared.activate(ignoringOtherApps: true)
        self.window = window
        let speaker = number(AudioObjectID(kAudioObjectSystemObject), kAudioHardwarePropertyDefaultOutputDevice)
        AudioDeviceCreateIOProcIDWithBlock(&silence, speaker, nil) { _, _, _, output, _ in
            for buffer in UnsafeMutableAudioBufferListPointer(output) { if let data = buffer.mData { memset(data, 0, Int(buffer.mDataByteSize)) } }
        }
        AudioDeviceStart(speaker, silence)
        let names = ["teams": "Microsoft Teams Call in progress", "teamsquit": "Microsoft Teams Call in progress", "webex": "On a call", "meet": "WebRTC has active PeerConnections", "meetbar": "WebRTC has active PeerConnections"]
        if let name = names[kind] {
            IOPMAssertionCreateWithName((kind.hasPrefix("meet") ? "PreventUserIdleSystemSleep" : "PreventUserIdleDisplaySleep") as CFString, IOPMAssertionLevel(kIOPMAssertionLevelOn), name as CFString, &held)
        }
        if kind == "zoom" {
            let helper = Process()
            helper.executableURL = Bundle.main.bundleURL.appendingPathComponent("Contents/Frameworks/CptHost.app/Contents/MacOS/CptHost")
            helper.arguments = ["host", "\(getpid())"]
            try? helper.run()
            self.helper = helper
        }
        let device = number(AudioObjectID(kAudioObjectSystemObject), kAudioHardwarePropertyDefaultInputDevice)
        AudioDeviceCreateIOProcIDWithBlock(&reader, device, nil) { _, _, _, _, _ in }
        let began = AudioDeviceStart(device, reader)
        print("JOINED \(kind) \(Bundle.main.bundleIdentifier ?? "none") input status \(began) helper \(helper?.isRunning ?? false)")
        next()
    }

    var isOver = false

    func hangUp() {
        isOver = true
        player?.stop()
        helper?.terminate()
        AudioDeviceStop(number(AudioObjectID(kAudioObjectSystemObject), kAudioHardwarePropertyDefaultOutputDevice), silence)
        IOPMAssertionRelease(held)
        AudioDeviceStop(number(AudioObjectID(kAudioObjectSystemObject), kAudioHardwarePropertyDefaultInputDevice), reader)
        web?.loadHTMLString("<!doctype html><title>Goodbye</title><h1>You left</h1>", baseURL: URL(string: "https://meet.google.com/landing"))
        print("HUNG UP \(Int(Date().timeIntervalSince1970))")
        DispatchQueue.main.asyncAfter(deadline: .now() + 15) { exit(0) }
    }

    func next() {
        guard !isOver else { return }
        let file = voices[turn % voices.count]
        turn += 1
        player = try? AVAudioPlayer(contentsOf: file)
        player?.delegate = self
        print("SAY \(Int(Date().timeIntervalSince1970)) \(file.deletingPathExtension().lastPathComponent) \(player?.play() ?? false) \(Int(player?.duration ?? 0))")
    }

    func audioPlayerDidFinishPlaying(_ player: AVAudioPlayer, successfully flag: Bool) {
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.7) { self.next() }
    }
}

final class Listener: NSObject, SCStreamOutput, SCStreamDelegate {
    var peak: Float = 0, buffers = 0, trouble = "none"
    func stream(_ stream: SCStream, didOutputSampleBuffer sample: CMSampleBuffer, of type: SCStreamOutputType) {
        guard type == .audio else { return }
        buffers += 1
        try? sample.withAudioBufferList { list, _ in
            for buffer in list {
                guard let data = buffer.mData else { continue }
                for value in UnsafeBufferPointer(start: data.assumingMemoryBound(to: Float.self), count: Int(buffer.mDataByteSize) / 4) { peak = max(peak, abs(value)) }
            }
        }
    }
    func stream(_ stream: SCStream, didStopWithError error: Error) { trouble = "\(error)" }
}

func hear(_ pid: Int32) async {
    do {
        let content = try await SCShareableContent.excludingDesktopWindows(false, onScreenWindowsOnly: false)
        let apps = content.applications.filter { $0.processID == pid }
        guard let display = content.displays.first, apps.count == 1 else { print("CONTROL app listed \(apps.count)"); return }
        let setup = SCStreamConfiguration()
        setup.capturesAudio = true
        setup.width = 2
        setup.height = 2
        let listener = Listener()
        let stream = SCStream(filter: SCContentFilter(display: display, including: apps, exceptingWindows: []), configuration: setup, delegate: listener)
        try stream.addStreamOutput(listener, type: .audio, sampleHandlerQueue: .global())
        try await stream.startCapture()
        try await Task.sleep(for: .seconds(8))
        try? await stream.stopCapture()
        print("CONTROL plain capture of \(apps[0].bundleIdentifier) buffers \(listener.buffers) peak \(listener.peak) trouble \(listener.trouble)")
    } catch { print("CONTROL failed \(error)") }
}

switch args.count > 1 ? args[1] : "" {
case "type":
    let source = CGEventSource(stateID: .hidSystemState)
    func key(_ code: CGKeyCode, _ flags: CGEventFlags, _ letter: Character? = nil) {
        for down in [true, false] {
            let event = CGEvent(keyboardEventSource: source, virtualKey: code, keyDown: down)
            event?.flags = flags
            if let letter {
                let unit = Array(String(letter).utf16)
                event?.keyboardSetUnicodeString(stringLength: unit.count, unicodeString: unit)
            }
            event?.post(tap: .cghidEventTap)
            usleep(20_000)
        }
    }
    key(37, .maskCommand)
    usleep(500_000)
    for letter in args[2] { key(0, [], letter); usleep(70_000) }
    usleep(1_200_000)
    key(36, [])
    print("TYPED")
case "windows":
    let found = CGWindowListCopyWindowInfo([.optionAll], kCGNullWindowID) as? [[String: Any]] ?? []
    for window in found where window["kCGWindowOwnerPID"] as? Int32 == Int32(args[2]) {
        let bounds = window["kCGWindowBounds"] as? [String: Double] ?? [:]
        let title = window["kCGWindowName"] as? String
        print("WINDOW layer \(window["kCGWindowLayer"] ?? "?") \(Int(bounds["Width"] ?? 0))x\(Int(bounds["Height"] ?? 0)) shown \(window["kCGWindowIsOnscreen"] as? Bool ?? false) title \(title.map { $0.isEmpty ? "empty" : "yes" } ?? "none")")
    }
case "hear":
    let wanted = Int32(args[2])!
    Task {
        await hear(wanted)
        exit(0)
    }
    RunLoop.main.run()
case "join":
    let app = NSApplication.shared
    app.setActivationPolicy(.regular)
    let call = Call(args[2], args[3])
    app.delegate = call
    signal(SIGTERM, SIG_IGN)
    let ending = DispatchSource.makeSignalSource(signal: SIGTERM, queue: .main)
    ending.setEventHandler { call.hangUp() }
    ending.resume()
    DispatchQueue.main.asyncAfter(deadline: .now() + 900) { call.helper?.terminate(); exit(0) }
    withExtendedLifetime((call, ending)) { app.run() }
case "microphone":
    var reader: AudioDeviceIOProcID?
    let device = number(AudioObjectID(kAudioObjectSystemObject), kAudioHardwarePropertyDefaultInputDevice)
    AudioDeviceCreateIOProcIDWithBlock(&reader, device, nil) { _, _, _, _, _ in }
    print("MICROPHONE open \(AudioDeviceStart(device, reader))")
    usleep(UInt32(Double(args[2])! * 1_000_000))
    AudioDeviceStop(device, reader)
case "host":
    let parent = Int32(args[2])!
    while kill(parent, 0) == 0 { sleep(1) }
case "users":
    var last = ["first"]
    while true {
        let now = users()
        if now != last { print("USERS \(String(format: "%.1f", Date().timeIntervalSince1970)) \(now.isEmpty ? "nobody" : now.joined(separator: " | "))") }
        last = now
        usleep(200_000)
    }
case "access":
    print("ACCESS accessibility \(AXIsProcessTrusted()) screen \(CGPreflightScreenCaptureAccess()) mic \(AVCaptureDevice.authorizationStatus(for: .audio).rawValue)")
case "menu":
    let app = AXUIElementCreateApplication(Int32(args[2])!)
    AXUIElementSetMessagingTimeout(app, 10)
    let began = Date()
    guard let bar = value(app, "AXExtrasMenuBar"), let item = (value(bar as! AXUIElement, "AXChildren") as? [AXUIElement])?.first else { print("MENU no answer after \(Date().timeIntervalSince(began))"); exit(0) }
    AXUIElementSetMessagingTimeout(item, 10)
    DispatchQueue.global().async { AXUIElementPerformAction(item, "AXPress" as CFString) }
    var rows = [AXUIElement]()
    for _ in 0..<100 where rows.isEmpty {
        usleep(100_000)
        rows = ((value(item, "AXChildren") as? [AXUIElement])?.first).flatMap { value($0, "AXChildren") as? [AXUIElement] } ?? []
    }
    print(String(format: "MENU %d rows after %.1f s", rows.count, Date().timeIntervalSince(began)))
    var chosen: AXUIElement?
    for (step, wanted) in args.dropFirst(3).enumerated() {
        if step > 0, let parent = chosen {
            rows = ((value(parent, "AXChildren") as? [AXUIElement])?.first).flatMap { value($0, "AXChildren") as? [AXUIElement] } ?? []
        }
        chosen = rows.first { (value($0, "AXTitle") as? String ?? "").lowercased().hasPrefix(wanted.lowercased()) }
        if chosen == nil {
            print("MENU missing \(wanted) in \(rows.compactMap { value($0, "AXTitle") as? String }.filter { !$0.isEmpty }.prefix(30))")
            break
        }
    }
    if let chosen, args.count > 3 {
        let result = AXUIElementPerformAction(chosen, "AXPress" as CFString)
        print("CHOSE \(args.dropFirst(3).joined(separator: " > ")) \(result.rawValue)")
    } else {
        for title in rows.compactMap({ value($0, "AXTitle") as? String }) where !title.isEmpty { print("ROW \(title)") }
        if let menu = (value(item, "AXChildren") as? [AXUIElement])?.first { AXUIElementPerformAction(menu, "AXCancel" as CFString) }
    }
case "watch":
    let pid = Int32(args[2])!, limit = Double(args[3])!
    let app = AXUIElementCreateApplication(pid)
    AXUIElementSetMessagingTimeout(app, 900)
    var worst = 0.0
    while kill(pid, 0) == 0 {
        let began = Date()
        let answered = value(app, "AXRole") != nil
        let took = Date().timeIntervalSince(began)
        worst = max(worst, took)
        if took > limit || !answered { print(String(format: "SLOW ANSWER %.1f s at %.0f answered %@", took, began.timeIntervalSince1970, answered ? "yes" : "no")) }
        usleep(300_000)
    }
    print(String(format: "WATCHED worst %.1f s", worst))
case "write":
    let source = CGEventSource(stateID: .hidSystemState)
    for letter in args[2] {
        let unit = Array(String(letter).utf16)
        for down in [true, false] {
            let event = CGEvent(keyboardEventSource: source, virtualKey: 0, keyDown: down)
            event?.flags = []
            event?.keyboardSetUnicodeString(stringLength: unit.count, unicodeString: unit)
            event?.post(tap: .cghidEventTap)
        }
        usleep(40_000)
    }
case "moving":
    let app = NSApplication.shared
    app.setActivationPolicy(.regular)
    let window = NSWindow(contentRect: NSRect(x: 60, y: 60, width: 640, height: 420), styleMask: [.titled], backing: .buffered, defer: false)
    window.title = "Moving page"
    let label = NSTextField(labelWithString: "0")
    label.font = .systemFont(ofSize: 150)
    label.frame = NSRect(x: 20, y: 80, width: 600, height: 240)
    window.contentView!.addSubview(label)
    window.makeKeyAndOrderFront(nil)
    app.activate(ignoringOtherApps: true)
    var count = 0
    let timer = Timer(timeInterval: 1, repeats: true) { _ in
        count += 1
        label.stringValue = "\(count * 7919 % 100_000)"
        window.backgroundColor = [NSColor.systemRed, .systemGreen, .systemBlue, .systemYellow][count % 4]
    }
    RunLoop.main.add(timer, forMode: .common)
    withExtendedLifetime(timer) { app.run() }
case "texts":
    let app = AXUIElementCreateApplication(Int32(args[2])!)
    AXUIElementSetMessagingTimeout(app, 10)
    var queue = value(app, "AXWindows") as? [AXUIElement] ?? []
    var index = 0, seen = Set<String>()
    while index < queue.count, index < 2500 {
        let item = queue[index]
        for name in ["AXTitle", "AXValue", "AXDescription"] {
            guard let text = value(item, name) as? String, !text.isEmpty, seen.insert(text).inserted else { continue }
            print("TEXT \(text.replacingOccurrences(of: "\n", with: " / ").prefix(700))")
        }
        queue += value(item, "AXChildren") as? [AXUIElement] ?? []
        index += 1
    }
case "cancel":
    let app = AXUIElementCreateApplication(Int32(args[2])!)
    AXUIElementSetMessagingTimeout(app, 10)
    if let bar = value(app, "AXExtrasMenuBar"), let item = (value(bar as! AXUIElement, "AXChildren") as? [AXUIElement])?.first, let menu = (value(item, "AXChildren") as? [AXUIElement])?.first {
        AXUIElementPerformAction(menu, "AXCancel" as CFString)
    }
case "close":
    let app = AXUIElementCreateApplication(Int32(args[2])!)
    AXUIElementSetMessagingTimeout(app, 10)
    for window in value(app, "AXWindows") as? [AXUIElement] ?? [] {
        if let button = value(window, "AXCloseButton") { AXUIElementPerformAction(button as! AXUIElement, "AXPress" as CFString) }
    }
case "press":
    let app = AXUIElementCreateApplication(Int32(args[2])!)
    AXUIElementSetMessagingTimeout(app, 10)
    var queue = value(app, "AXWindows") as? [AXUIElement] ?? []
    var index = 0
    while index < queue.count, index < 2500 {
        let item = queue[index]
        if value(item, "AXRole") as? String == "AXButton", ["AXTitle", "AXDescription"].contains(where: { value(item, $0) as? String == args[3] }) {
            print("PRESSED \(args[3]) \(AXUIElementPerformAction(item, "AXPress" as CFString).rawValue)")
            exit(0)
        }
        queue += value(item, "AXChildren") as? [AXUIElement] ?? []
        index += 1
    }
    print("NOT FOUND \(args[3]) in \(queue.count) items")
default: exit(2)
}
