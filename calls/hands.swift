import AVFoundation
import AppKit
import ApplicationServices
import CoreAudio
import ScreenCaptureKit

setbuf(stdout, nil)
let place = ProcessInfo.processInfo.environment
guard place["RECALL_CLOUD_JOB"] == "1", place["GITHUB_ACTIONS"] == "true", place["RUNNER_ENVIRONMENT"] == "github-hosted" else { print("Only for GitHub's Macs."); exit(3) }
let args = CommandLine.arguments
let system = AudioObjectID(kAudioObjectSystemObject)

func now() -> String { String(format: "%.2f", Date().timeIntervalSince1970) }

func number(_ object: AudioObjectID, _ selector: AudioObjectPropertySelector) -> UInt32 {
    var address = AudioObjectPropertyAddress(mSelector: selector, mScope: kAudioObjectPropertyScopeGlobal, mElement: kAudioObjectPropertyElementMain)
    var value: UInt32 = 0, size: UInt32 = 4
    return AudioObjectGetPropertyData(object, &address, 0, nil, &size, &value) == noErr ? value : 0
}

func words(_ object: AudioObjectID, _ selector: AudioObjectPropertySelector) -> String {
    var address = AudioObjectPropertyAddress(mSelector: selector, mScope: kAudioObjectPropertyScopeGlobal, mElement: kAudioObjectPropertyElementMain)
    var value: Unmanaged<CFString>?
    var size = UInt32(MemoryLayout<Unmanaged<CFString>?>.size)
    guard AudioObjectGetPropertyData(object, &address, 0, nil, &size, &value) == noErr else { return "unreadable" }
    return value?.takeRetainedValue() as String? ?? "none"
}

func objects(_ selector: AudioObjectPropertySelector) -> [AudioObjectID] {
    var address = AudioObjectPropertyAddress(mSelector: selector, mScope: kAudioObjectPropertyScopeGlobal, mElement: kAudioObjectPropertyElementMain)
    var size: UInt32 = 0
    guard AudioObjectGetPropertyDataSize(system, &address, 0, nil, &size) == noErr, size > 0 else { return [] }
    var list = [AudioObjectID](repeating: 0, count: Int(size) / 4)
    return AudioObjectGetPropertyData(system, &address, 0, nil, &size, &list) == noErr ? list : []
}

func channels(_ device: AudioObjectID, _ scope: AudioObjectPropertyScope) -> Int {
    var address = AudioObjectPropertyAddress(mSelector: kAudioDevicePropertyStreamConfiguration, mScope: scope, mElement: kAudioObjectPropertyElementMain)
    var size: UInt32 = 0
    guard AudioObjectGetPropertyDataSize(device, &address, 0, nil, &size) == noErr, size > 0 else { return 0 }
    let raw = UnsafeMutableRawPointer.allocate(byteCount: Int(size), alignment: 16)
    defer { raw.deallocate() }
    guard AudioObjectGetPropertyData(device, &address, 0, nil, &size, raw) == noErr else { return 0 }
    let buffers = UnsafeMutableAudioBufferListPointer(raw.assumingMemoryBound(to: AudioBufferList.self))
    return buffers.reduce(0) { $0 + Int($1.mNumberChannels) }
}

func code(_ value: UInt32) -> String {
    String(decoding: [24, 16, 8, 0].map { UInt8((value >> $0) & 255) }, as: UTF8.self)
}

func users() -> [String] {
    objects(kAudioHardwarePropertyProcessObjectList).compactMap { object in
        let input = number(object, kAudioProcessPropertyIsRunningInput), output = number(object, kAudioProcessPropertyIsRunningOutput)
        guard input > 0 || output > 0 else { return nil }
        return "\(words(object, kAudioProcessPropertyBundleID)) in\(input) out\(output)"
    }.sorted()
}

func value(_ element: AXUIElement, _ name: String) -> CFTypeRef? {
    var found: CFTypeRef?
    return AXUIElementCopyAttributeValue(element, name as CFString, &found) == .success ? found : nil
}

struct Shown {
    var buttons: [(title: String, element: AXUIElement)] = []
    var texts: [String] = []
}

func look(_ window: AXUIElement) -> Shown {
    var shown = Shown(), queue = [window], index = 0
    while index < queue.count, index < 800 {
        let item = queue[index]
        index += 1
        let role = value(item, "AXRole") as? String ?? ""
        let names = ["AXTitle", "AXDescription", "AXValue"].compactMap { value(item, $0) as? String }.filter { !$0.isEmpty }
        if role == "AXButton", let title = names.first { shown.buttons.append((title, item)) }
        if role == "AXStaticText", let text = names.first { shown.texts.append(text) }
        queue += value(item, "AXChildren") as? [AXUIElement] ?? []
    }
    return shown
}

func windows(of pid: Int32) -> [AXUIElement] {
    let app = AXUIElementCreateApplication(pid)
    AXUIElementSetMessagingTimeout(app, 3)
    return value(app, "AXWindows") as? [AXUIElement] ?? []
}

final class Microphone {
    private var device = AudioObjectID(0), reader: AudioDeviceIOProcID?
    var peak: Float = 0

    func open() -> OSStatus {
        guard reader == nil else { return noErr }
        device = number(system, kAudioHardwarePropertyDefaultInputDevice)
        let made = AudioDeviceCreateIOProcIDWithBlock(&reader, device, nil) { [weak self] _, input, _, _, _ in
            for buffer in UnsafeMutableAudioBufferListPointer(UnsafeMutablePointer(mutating: input)) {
                guard let data = buffer.mData else { continue }
                for value in UnsafeBufferPointer(start: data.assumingMemoryBound(to: Float.self), count: Int(buffer.mDataByteSize) / 4) {
                    self?.peak = max(self?.peak ?? 0, abs(value))
                }
            }
        }
        guard made == noErr else { return made }
        let quiet = inputOnly()
        if quiet != noErr { print("MICROPHONE output still on \(quiet)") }
        return AudioDeviceStart(device, reader)
    }

    private func inputOnly() -> OSStatus {
        guard let reader else { return noErr }
        var address = AudioObjectPropertyAddress(mSelector: kAudioDevicePropertyStreams, mScope: kAudioObjectPropertyScopeOutput, mElement: kAudioObjectPropertyElementMain)
        var size: UInt32 = 0
        guard AudioObjectGetPropertyDataSize(device, &address, 0, nil, &size) == noErr, size >= 4 else { return noErr }
        let streams = Int(size) / 4, length = 12 + 4 * streams
        let usage = UnsafeMutableRawPointer.allocate(byteCount: length, alignment: 8)
        defer { usage.deallocate() }
        usage.initializeMemory(as: UInt8.self, repeating: 0, count: length)
        usage.storeBytes(of: unsafeBitCast(reader, to: UInt.self), as: UInt.self)
        usage.storeBytes(of: UInt32(streams), toByteOffset: 8, as: UInt32.self)
        address.mSelector = kAudioDevicePropertyIOProcStreamUsage
        return AudioObjectSetPropertyData(device, &address, 0, nil, UInt32(length), usage)
    }

    func close() {
        guard let reader else { return }
        AudioDeviceStop(device, reader)
        AudioDeviceDestroyIOProcID(device, reader)
        self.reader = nil
    }
}

func readLines(_ handle: @escaping ([String]) -> Void, atEnd: @escaping () -> Void) {
    Thread.detachNewThread {
        while let line = readLine() {
            let parts = line.split(separator: " ", maxSplits: 1).map(String.init)
            if !parts.isEmpty { DispatchQueue.main.async { handle(parts) } }
        }
        DispatchQueue.main.async { atEnd() }
    }
}

final class App: NSObject, NSApplicationDelegate, AVAudioPlayerDelegate {
    var window: NSWindow?, player: AVAudioPlayer?, recorder: AVAudioRecorder?, engine: AVAudioEngine?
    let microphone = Microphone()
    let message = FileManager.default.temporaryDirectory.appendingPathComponent("message-\(getpid()).wav")

    func applicationDidFinishLaunching(_ notification: Notification) {
        let window = NSWindow(contentRect: NSRect(x: 80, y: 80, width: 640, height: 400), styleMask: [.titled], backing: .buffered, defer: false)
        window.title = Bundle.main.infoDictionary?["CFBundleName"] as? String ?? "Made-up app"
        window.makeKeyAndOrderFront(nil)
        NSApplication.shared.activate(ignoringOtherApps: true)
        self.window = window
        print("APP \(now()) open")
        readLines({ self.take($0) }, atEnd: { exit(0) })
    }

    func take(_ line: [String]) {
        let file = line.count > 1 ? URL(fileURLWithPath: line[1]) : nil
        switch line[0] {
        case "mic-on": print("APP \(now()) mic-on \(microphone.open())")
        case "mic-off":
            microphone.close()
            print("APP \(now()) mic-off")
        case "say":
            guard let file else { return }
            player = try? AVAudioPlayer(contentsOf: file)
            player?.delegate = self
            print("APP \(now()) say \(file.lastPathComponent) \(player?.play() ?? false)")
        case "hush":
            player?.stop()
            print("APP \(now()) hush")
        case "record":
            let setup: [String: Any] = [AVFormatIDKey: kAudioFormatLinearPCM, AVSampleRateKey: 48_000, AVNumberOfChannelsKey: 1]
            recorder = try? AVAudioRecorder(url: message, settings: setup)
            print("APP \(now()) record \(recorder?.record() ?? false)")
        case "record-end":
            recorder?.stop()
            recorder = nil
            print("APP \(now()) record-end")
        case "listen-back":
            player = try? AVAudioPlayer(contentsOf: message)
            player?.delegate = self
            print("APP \(now()) listen-back \(player?.play() ?? false)")
        case "hear-myself":
            let engine = AVAudioEngine()
            let format = engine.inputNode.outputFormat(forBus: 0)
            guard format.sampleRate > 0, format.channelCount > 0 else {
                print("APP \(now()) hear-myself no input")
                return
            }
            engine.connect(engine.inputNode, to: engine.mainMixerNode, format: format)
            do {
                try engine.start()
                print("APP \(now()) hear-myself true")
            } catch { print("APP \(now()) hear-myself \(error)") }
            self.engine = engine
        case "hear-myself-end":
            engine?.stop()
            engine = nil
            print("APP \(now()) hear-myself-end")
        case "leave":
            player?.stop()
            microphone.close()
            window?.title = "Call ended"
            print("APP \(now()) leave")
        case "quit":
            print("APP \(now()) quit")
            _exit(0)
        default: print("APP \(now()) unknown \(line[0])")
        }
    }

    func audioPlayerDidFinishPlaying(_ player: AVAudioPlayer, successfully flag: Bool) { print("APP \(now()) said") }
}

final class Heard: NSObject, SCStreamOutput, @unchecked Sendable {
    private let lock = NSLock()
    private var peak: Float = 0, sum = 0.0, count = 0, buffers = 0

    func stream(_ stream: SCStream, didOutputSampleBuffer sample: CMSampleBuffer, of type: SCStreamOutputType) {
        guard type == .audio else { return }
        try? sample.withAudioBufferList { list, _ in
            lock.withLock {
                buffers += 1
                for buffer in list {
                    guard let data = buffer.mData else { continue }
                    for value in UnsafeBufferPointer(start: data.assumingMemoryBound(to: Float.self), count: Int(buffer.mDataByteSize) / 4) {
                        peak = max(peak, abs(value))
                        sum += Double(value * value)
                        count += 1
                    }
                }
            }
        }
    }

    var text: String { lock.withLock { String(format: "peak %.4f average %.5f seconds %.1f buffers %d", peak, (sum / Double(max(count, 1))).squareRoot(), Double(count) / 48_000, buffers) } }
}

final class Keeper: NSObject, SCStreamOutput, @unchecked Sendable {
    private let file: FileHandle
    private var begun = false
    private var second = 0
    private var count = 0
    private var peak: Float = 0

    init(_ file: FileHandle) { self.file = file }

    func stream(_ stream: SCStream, didOutputSampleBuffer sample: CMSampleBuffer, of type: SCStreamOutputType) {
        guard type == .audio else { return }
        try? sample.withAudioBufferList { list, _ in
            guard let buffer = list.first, let data = buffer.mData else { return }
            let values = UnsafeBufferPointer(start: data.assumingMemoryBound(to: Float.self), count: Int(buffer.mDataByteSize) / 4)
            if !begun {
                begun = true
                print(String(format: "KEEP %.3f", Date().timeIntervalSince1970 - Double(values.count) / 16_000))
            }
            let whole = values.map { Int16(max(-1, min(1, $0)) * 32_767) }
            file.write(whole.withUnsafeBufferPointer { Data(buffer: $0) })
            let now = Int(Date().timeIntervalSince1970)
            if now != second {
                if second > 0 { print(String(format: "SECOND %d samples %d peak %.4f", second, count, peak)) }
                (second, count, peak) = (now, 0, 0)
            }
            count += values.count
            peak = max(peak, values.map { abs($0) }.max() ?? 0)
        }
    }
}

func listen(_ filter: SCContentFilter, _ heard: Heard, _ queue: DispatchQueue) async throws -> SCStream {
    let setup = SCStreamConfiguration()
    setup.capturesAudio = true
    setup.sampleRate = 48_000
    setup.channelCount = 1
    setup.width = 2
    setup.height = 2
    let stream = SCStream(filter: filter, configuration: setup, delegate: nil)
    try stream.addStreamOutput(heard, type: .audio, sampleHandlerQueue: queue)
    try await stream.startCapture()
    return stream
}

func compare(_ pid: Int32, _ seconds: Double) async throws {
    let content = try await SCShareableContent.excludingDesktopWindows(false, onScreenWindowsOnly: false)
    guard let display = content.displays.first else { throw CocoaError(.featureUnsupported) }
    let mine = content.applications.filter { $0.processID == pid }
    print("CAPTURE app in macOS's list \(mine.map(\.bundleIdentifier))")
    let queue = DispatchQueue(label: "heard"), alone = Heard(), whole = Heard()
    var streams = [try await listen(SCContentFilter(display: display, excludingApplications: [], exceptingWindows: []), whole, queue)]
    if !mine.isEmpty { streams.append(try await listen(SCContentFilter(display: display, including: mine, exceptingWindows: []), alone, queue)) }
    try await Task.sleep(nanoseconds: UInt64(seconds * 1_000_000_000))
    for stream in streams { try? await stream.stopCapture() }
    print("CAPTURE only the app: \(alone.text) | whole Mac: \(whole.text)")
}

switch args.count > 1 ? args[1] : "" {
case "capture":
    guard let pid = Int32(args[2]), let seconds = Double(args[3]) else { exit(2) }
    Task.detached {
        do { try await compare(pid, seconds) } catch {
            print("CAPTURE failed \(error.localizedDescription)")
            exit(4)
        }
        exit(0)
    }
    RunLoop.main.run()
case "questions":
    let all = CGWindowListCopyWindowInfo([.optionOnScreenOnly, .excludeDesktopElements], kCGNullWindowID) as? [[String: Any]] ?? []
    let owners = Set(all.compactMap { $0[kCGWindowOwnerName as String] as? String })
    print("windows of \(owners.sorted().joined(separator: ", "))")
    for name in ["UserNotificationCenter", "CoreServicesUIAgent", "universalAccessAuthWarn"] {
        for one in NSWorkspace.shared.runningApplications where one.executableURL?.lastPathComponent == name {
            for window in windows(of: one.processIdentifier) { print("\(name): \(look(window).texts.joined(separator: " / "))") }
        }
    }
case "allow-chrome":
    guard ProcessInfo.processInfo.environment["GITHUB_ACTIONS"] == "true", ProcessInfo.processInfo.environment["RUNNER_ENVIRONMENT"] == "github-hosted" else { print("only on GitHub's Macs"); exit(3) }
    for one in NSWorkspace.shared.runningApplications where one.executableURL?.lastPathComponent == "UserNotificationCenter" {
        for window in windows(of: one.processIdentifier) {
            let shown = look(window)
            guard shown.texts.contains(where: { $0.contains("Google Chrome") && $0.lowercased().contains("microphone") }), let button = shown.buttons.first(where: { $0.title == "Allow" || $0.title == "OK" }) else { continue }
            print("\(button.title) \(AXUIElementPerformAction(button.element, "AXPress" as CFString).rawValue)")
            exit(0)
        }
    }
    print("no such question")
    exit(4)
case "access":
    print("ACCESS accessibility \(AXIsProcessTrusted()) screen \(CGPreflightScreenCaptureAccess()) mic \(AVCaptureDevice.authorizationStatus(for: .audio).rawValue)")
case "devices":
    let input = number(system, kAudioHardwarePropertyDefaultInputDevice), output = number(system, kAudioHardwarePropertyDefaultOutputDevice)
    for device in objects(kAudioHardwarePropertyDevices) {
        print("DEVICE \(words(device, kAudioDevicePropertyDeviceUID)) | \(words(device, kAudioObjectPropertyName)) | \(code(number(device, kAudioDevicePropertyTransportType))) | in \(channels(device, kAudioObjectPropertyScopeInput)) out \(channels(device, kAudioObjectPropertyScopeOutput))\(device == input ? " | default input" : "")\(device == output ? " | default output" : "")")
    }
case "use-input", "use-output":
    let isInput = args[1] == "use-input"
    guard var device = objects(kAudioHardwarePropertyDevices).first(where: { words($0, kAudioDevicePropertyDeviceUID) == args[2] }) else { print("NO DEVICE"); exit(4) }
    var address = AudioObjectPropertyAddress(mSelector: isInput ? kAudioHardwarePropertyDefaultInputDevice : kAudioHardwarePropertyDefaultOutputDevice, mScope: kAudioObjectPropertyScopeGlobal, mElement: kAudioObjectPropertyElementMain)
    let status = AudioObjectSetPropertyData(system, &address, 0, nil, 4, &device)
    print("\(args[1]) \(status)")
    if isInput {
        var rateAddress = AudioObjectPropertyAddress(mSelector: kAudioDevicePropertyNominalSampleRate, mScope: kAudioObjectPropertyScopeGlobal, mElement: kAudioObjectPropertyElementMain)
        var rate: Float64 = 0, size: UInt32 = 8
        if AudioObjectGetPropertyData(number(system, kAudioHardwarePropertyDefaultOutputDevice), &rateAddress, 0, nil, &size, &rate) == noErr {
            print("RATE \(rate) \(AudioObjectSetPropertyData(device, &rateAddress, 0, nil, 8, &rate))")
            usleep(500_000)
        }
    }
    exit(status == noErr ? 0 : 4)
case "level":
    let microphone = Microphone()
    let status = microphone.open()
    usleep(UInt32((Double(args[2]) ?? 3) * 1_000_000))
    microphone.close()
    print("LEVEL status \(status) peak \(microphone.peak)")
case "voice":
    var player: AVPlayer?
    let ended = NotificationCenter.default.addObserver(forName: AVPlayerItem.didPlayToEndTimeNotification, object: nil, queue: .main) { _ in print("VOICE \(now()) ended") }
    readLines({ line in
        let file = URL(fileURLWithPath: line.joined(separator: " "))
        let next = AVPlayer(url: file)
        next.audioOutputDeviceUniqueID = args[2]
        next.play()
        player = next
        print("VOICE \(now()) start \(file.deletingPathExtension().lastPathComponent)")
    }, atEnd: { exit(0) })
    withExtendedLifetime((ended, player)) { RunLoop.main.run() }
case "app":
    DispatchQueue.main.asyncAfter(deadline: .now() + 900) { exit(0) }
    MainActor.assumeIsolated {
        let app = NSApplication.shared, delegate = App()
        app.setActivationPolicy(.regular)
        app.delegate = delegate
        withExtendedLifetime(delegate) { app.run() }
    }
case "users":
    var last = ["first"]
    while true {
        let found = users()
        if found != last { print("USERS \(now()) \(found.isEmpty ? "nobody" : found.joined(separator: " | "))") }
        last = found
        usleep(200_000)
    }
case "cards":
    guard let pid = Int32(args[2]) else { exit(2) }
    let wanted = Set(args.dropFirst(3))
    var last = "", misses = 0
    while kill(pid, 0) == 0 {
        let card = windows(of: pid).lazy.map(look).first { shown in shown.buttons.contains { wanted.contains($0.title) } }
        let found = card.map { "\($0.buttons.map(\.title).joined(separator: ", ")) | \($0.texts.joined(separator: " / ").replacingOccurrences(of: "\n", with: " "))" } ?? ""
        if found.isEmpty, !last.isEmpty, misses < 2 {
            misses += 1
            usleep(250_000)
            continue
        }
        misses = 0
        if found != last { print(found.isEmpty ? "GONE \(now())" : "CARD \(now()) \(found)") }
        last = found
        usleep(250_000)
    }
case "keep":
    guard FileManager.default.createFile(atPath: args[2], contents: nil), let file = FileHandle(forWritingAtPath: args[2]) else { exit(2) }
    let keeper = Keeper(file)
    Task.detached {
        do {
            let content = try await SCShareableContent.excludingDesktopWindows(false, onScreenWindowsOnly: false)
            guard let display = content.displays.first else { exit(4) }
            let setup = SCStreamConfiguration()
            setup.capturesAudio = true
            setup.sampleRate = 16_000
            setup.channelCount = 1
            setup.width = 2
            setup.height = 2
            let stream = SCStream(filter: SCContentFilter(display: display, excludingApplications: [], exceptingWindows: []), configuration: setup, delegate: nil)
            try stream.addStreamOutput(keeper, type: .audio, sampleHandlerQueue: DispatchQueue(label: "keeper"))
            try await stream.startCapture()
            try await Task.sleep(nanoseconds: 600_000_000_000)
            try? await stream.stopCapture()
            exit(0)
        } catch {
            print("KEEP failed \(error.localizedDescription)")
            exit(4)
        }
    }
    RunLoop.main.run()
case "press":
    guard let pid = Int32(args[2]) else { exit(2) }
    for window in windows(of: pid) {
        if let button = look(window).buttons.first(where: { args.dropFirst(3).contains($0.title) }) {
            print("PRESSED \(now()) \(button.title) \(AXUIElementPerformAction(button.element, "AXPress" as CFString).rawValue)")
            exit(0)
        }
    }
    print("NOT FOUND \(args.dropFirst(3).joined(separator: ", "))")
    exit(4)
default: exit(2)
}
