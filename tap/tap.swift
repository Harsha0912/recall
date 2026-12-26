import AppKit
import ApplicationServices
import CoreAudio
import ScreenCaptureKit

setbuf(stdout, nil)
let place = ProcessInfo.processInfo.environment
let arguments = CommandLine.arguments
let began = Date()
let system = AudioObjectID(kAudioObjectSystemObject)

func say(_ text: String) { print(String(format: "TAP %5.1f ", Date().timeIntervalSince(began)) + text) }

func address(_ selector: AudioObjectPropertySelector) -> AudioObjectPropertyAddress {
    AudioObjectPropertyAddress(mSelector: selector, mScope: kAudioObjectPropertyScopeGlobal, mElement: kAudioObjectPropertyElementMain)
}

func number(_ object: AudioObjectID, _ selector: AudioObjectPropertySelector) -> UInt32 {
    var wanted = address(selector), value: UInt32 = 0, size: UInt32 = 4
    return AudioObjectGetPropertyData(object, &wanted, 0, nil, &size, &value) == noErr ? value : 0
}

func words(_ object: AudioObjectID, _ selector: AudioObjectPropertySelector) -> String {
    var wanted = address(selector), value: Unmanaged<CFString>?
    var size = UInt32(MemoryLayout<Unmanaged<CFString>?>.size)
    guard AudioObjectGetPropertyData(object, &wanted, 0, nil, &size, &value) == noErr else { return "" }
    return value?.takeRetainedValue() as String? ?? ""
}

func processes() -> [AudioObjectID] {
    var wanted = address(kAudioHardwarePropertyProcessObjectList), size: UInt32 = 0
    guard AudioObjectGetPropertyDataSize(system, &wanted, 0, nil, &size) == noErr, size > 0 else { return [] }
    var list = [AudioObjectID](repeating: 0, count: Int(size) / 4)
    return AudioObjectGetPropertyData(system, &wanted, 0, nil, &size, &list) == noErr ? list : []
}

func path(_ pid: pid_t) -> String {
    var buffer = [CChar](repeating: 0, count: 4096)
    return proc_pidpath(pid, &buffer, 4096) > 0 ? String(cString: buffer) : ""
}

let responsible: (@convention(c) (pid_t) -> pid_t)? = dlsym(
    UnsafeMutableRawPointer(bitPattern: -2),
    "responsibility_get_pid_responsible_for_pid"
).map { unsafeBitCast($0, to: (@convention(c) (pid_t) -> pid_t).self) }

func playing(for main: pid_t) -> [AudioObjectID] {
    let folder = path(main).components(separatedBy: "/Contents/MacOS/").first ?? ""
    return processes().filter { object in
        guard number(object, kAudioProcessPropertyIsRunningOutput) == 1 else { return false }
        let pid = pid_t(bitPattern: number(object, kAudioProcessPropertyPID))
        let isInside = !folder.isEmpty && path(pid).hasPrefix(folder + "/")
        return pid == main || isInside || responsible?(pid) == main
    }
}

final class Listener {
    let lock = NSLock()
    let rate: Double, tone: Double
    var peak: Float = 0, count = 0, energy = 0.0, real = 0.0, imaginary = 0.0

    init(rate: Double, tone: Double) {
        self.rate = rate
        self.tone = tone
    }

    func take(_ list: UnsafePointer<AudioBufferList>) {
        lock.lock()
        defer { lock.unlock() }
        guard let buffer = UnsafeMutableAudioBufferListPointer(UnsafeMutablePointer(mutating: list)).last,
            let data = buffer.mData
        else { return }
        let channels = max(Int(buffer.mNumberChannels), 1)
        let samples = UnsafeBufferPointer(start: data.assumingMemoryBound(to: Float.self), count: Int(buffer.mDataByteSize) / 4)
        for index in stride(from: 0, to: samples.count, by: channels) {
            let value = Double(samples[index]), angle = 2 * Double.pi * tone * Double(count) / rate
            peak = max(peak, abs(samples[index]))
            energy += value * value
            real += value * cos(angle)
            imaginary += value * sin(angle)
            count += 1
        }
    }

    var result: String {
        lock.lock()
        defer { lock.unlock() }
        let share = energy > 0 ? 2 * (real * real + imaginary * imaginary) / Double(count) / energy : 0
        let heard = peak >= 0.01 && share >= 0.9
        return String(format: "%@ peak %.4f tone share %.3f seconds %.1f", heard ? "HEARD" : "NOT HEARD", peak, share, Double(count) / rate)
    }
}

func check(_ status: OSStatus, _ step: String) {
    say("\(step) answered \(status)")
    if status != noErr { exit(4) }
}

func measure(_ main: pid_t, _ seconds: Double, _ tone: Double) {
    let mine = playing(for: main)
    for object in mine {
        let pid = pid_t(bitPattern: number(object, kAudioProcessPropertyPID))
        say("records \(words(object, kAudioProcessPropertyBundleID)) \(URL(fileURLWithPath: path(pid)).lastPathComponent)")
    }
    guard !mine.isEmpty else {
        say("NOTHING PLAYS")
        exit(3)
    }
    let me = responsible?(getpid()) ?? -1
    say("macOS holds responsible: \(URL(fileURLWithPath: path(me)).lastPathComponent) | screen recording allowed \(CGPreflightScreenCaptureAccess()) | own sentence \(Bundle.main.object(forInfoDictionaryKey: "NSAudioCaptureUsageDescription") != nil)")
    let wanted = CATapDescription(monoMixdownOfProcesses: mine)
    wanted.isPrivate = true
    wanted.muteBehavior = .unmuted
    var tap = AudioObjectID(kAudioObjectUnknown)
    say("asks for the tap")
    check(AudioHardwareCreateProcessTap(wanted, &tap), "tap")
    var format = AudioStreamBasicDescription(), size = UInt32(MemoryLayout<AudioStreamBasicDescription>.size)
    var formatAddress = address(kAudioTapPropertyFormat)
    check(AudioObjectGetPropertyData(tap, &formatAddress, 0, nil, &size, &format), "format")
    let output = words(number(system, kAudioHardwarePropertyDefaultOutputDevice), kAudioDevicePropertyDeviceUID)
    let setup: [String: Any] = [
        kAudioAggregateDeviceNameKey: "Made-up tap",
        kAudioAggregateDeviceUIDKey: UUID().uuidString,
        kAudioAggregateDeviceMainSubDeviceKey: output,
        kAudioAggregateDeviceIsPrivateKey: true,
        kAudioAggregateDeviceIsStackedKey: false,
        kAudioAggregateDeviceTapAutoStartKey: true,
        kAudioAggregateDeviceSubDeviceListKey: [[kAudioSubDeviceUIDKey: output]],
        kAudioAggregateDeviceTapListKey: [
            [kAudioSubTapUIDKey: wanted.uuid.uuidString, kAudioSubTapDriftCompensationKey: true]
        ],
    ]
    var device = AudioObjectID(kAudioObjectUnknown), reader: AudioDeviceIOProcID?
    check(AudioHardwareCreateAggregateDevice(setup as CFDictionary, &device), "device")
    let listener = Listener(rate: format.mSampleRate > 0 ? format.mSampleRate : 48_000, tone: tone)
    check(
        AudioDeviceCreateIOProcIDWithBlock(&reader, device, DispatchQueue(label: "tap")) { _, input, _, _, _ in
            listener.take(input)
        },
        "reader"
    )
    say("starts recording")
    check(AudioDeviceStart(device, reader), "start")
    Thread.sleep(forTimeInterval: seconds)
    say("RESULT \(listener.result)")
    AudioDeviceStop(device, reader)
    if let reader { AudioDeviceDestroyIOProcID(device, reader) }
    AudioHardwareDestroyAggregateDevice(device)
    AudioHardwareDestroyProcessTap(tap)
    say("closed")
}

func value(_ element: AXUIElement, _ name: String) -> CFTypeRef? {
    var found: CFTypeRef?
    return AXUIElementCopyAttributeValue(element, name as CFString, &found) == .success ? found : nil
}

func texts(_ pid: pid_t) -> [String] {
    let app = AXUIElementCreateApplication(pid)
    AXUIElementSetMessagingTimeout(app, 2)
    var queue = value(app, "AXWindows") as? [AXUIElement] ?? [], index = 0, found: [String] = []
    while index < queue.count, index < 200 {
        let item = queue[index]
        index += 1
        let role = value(item, "AXRole") as? String ?? ""
        if role == "AXButton" || role == "AXStaticText" {
            let text = ["AXTitle", "AXValue", "AXDescription"].compactMap { value(item, $0) as? String }.first { !$0.isEmpty }
            if let text { found.append(role == "AXButton" ? "[\(text)]" : text) }
        }
        queue += value(item, "AXChildren") as? [AXUIElement] ?? []
    }
    return found
}

func questions() {
    let known = ["UserNotificationCenter", "universalAccessAuthWarn", "CoreServicesUIAgent", "SecurityAgent", "tccd"]
    let list = CGWindowListCopyWindowInfo([.optionOnScreenOnly], kCGNullWindowID) as? [[String: Any]] ?? []
    var seen = Set<pid_t>()
    for window in list {
        let owner = window[kCGWindowOwnerName as String] as? String ?? "", pid = window[kCGWindowOwnerPID as String] as? pid_t ?? 0
        guard known.contains(owner), seen.insert(pid).inserted else { continue }
        print("QUESTION from \(owner): \(texts(pid).joined(separator: " / ").replacingOccurrences(of: "\n", with: " "))")
    }
    if seen.isEmpty { print("QUESTION none on screen") }
}

switch arguments.count > 1 ? arguments[1] : "" {
case "who":
    guard place["GITHUB_ACTIONS"] == "true", let main = pid_t(arguments[2]) else { exit(2) }
    print("PLAYS \(playing(for: main).count)")
case "questions":
    guard place["GITHUB_ACTIONS"] == "true" else { exit(2) }
    questions()
case "measure":
    guard arguments.count == 6, arguments[5] == "github-mac", NSUserName() == "runner", let main = pid_t(arguments[2]), let seconds = Double(arguments[3]), let tone = Double(arguments[4])
    else { exit(2) }
    DispatchQueue.main.asyncAfter(deadline: .now() + 45) {
        say("GAVE UP after 45 seconds, a step never answered")
        exit(5)
    }
    Thread.detachNewThread {
        measure(main, seconds, tone)
        exit(0)
    }
    RunLoop.main.run()
default: exit(2)
}
