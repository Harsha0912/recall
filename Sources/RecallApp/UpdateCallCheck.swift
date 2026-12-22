import CoreAudio
import RecallScreen

nonisolated struct UpdateCallCheck: Sendable {
    struct Sound: Equatable, Sendable {
        let bundleID: String
        let input: Bool
        let output: Bool
    }

    private static let callApps = [
        "us.zoom.xos",
        "com.microsoft.teams",
        "cisco-systems.spark",
        "com.apple.facetime",
        "com.apple.avconferenced",
    ]

    private static let microphoneApps = [
        "com.tinyspeck.slackmacgap",
        "com.hnc.discord",
        "net.whatsapp.whatsapp",
        "org.whispersystems.signal-desktop",
        "ru.keepcoder.telegram",
        "com.tdesktop.telegram",
        "org.telegram.desktop",
        "com.apple.webkit.gpu",
        "org.mozilla.plugincontainer",
    ]

    private static let browsers = BrowserURLReader.browserBundleIDs.map { $0.lowercased() }

    private let sounds: @Sendable () -> [Sound]

    init(sounds: @escaping @Sendable () -> [Sound] = { Self.current() }) {
        self.sounds = sounds
    }

    var onCall: Bool {
        sounds().contains { sound in
            let bundleID = sound.bundleID.lowercased()
            func isOne(of apps: [String]) -> Bool { apps.contains(where: bundleID.hasPrefix) }
            return (sound.input || sound.output) && isOne(of: Self.callApps)
                || sound.input
                    && (isOne(of: Self.microphoneApps) || isOne(of: Self.browsers))
        }
    }

    private static func current() -> [Sound] {
        guard #available(macOS 14.2, *) else { return [] }
        return (objects() ?? objects() ?? []).compactMap { object in
            let input = isRunning(object, kAudioProcessPropertyIsRunningInput)
            let output = isRunning(object, kAudioProcessPropertyIsRunningOutput)
            guard input || output, let bundleID = bundleID(object) else { return nil }
            return Sound(bundleID: bundleID, input: input, output: output)
        }
    }

    private static func address(_ selector: AudioObjectPropertySelector)
        -> AudioObjectPropertyAddress
    {
        AudioObjectPropertyAddress(
            mSelector: selector,
            mScope: kAudioObjectPropertyScopeGlobal,
            mElement: kAudioObjectPropertyElementMain
        )
    }

    @available(macOS 14.2, *)
    private static func objects() -> [AudioObjectID]? {
        let system = AudioObjectID(kAudioObjectSystemObject)
        var address = address(kAudioHardwarePropertyProcessObjectList)
        var size: UInt32 = 0
        guard AudioObjectGetPropertyDataSize(system, &address, 0, nil, &size) == noErr,
            size > 0, size <= 65_536
        else { return nil }
        var objects = [AudioObjectID](
            repeating: 0,
            count: Int(size) / MemoryLayout<AudioObjectID>.size
        )
        guard AudioObjectGetPropertyData(system, &address, 0, nil, &size, &objects) == noErr else {
            return nil
        }
        return Array(objects.prefix(Int(size) / MemoryLayout<AudioObjectID>.size))
    }

    private static func isRunning(_ object: AudioObjectID, _ selector: AudioObjectPropertySelector)
        -> Bool
    {
        var address = address(selector)
        var value: UInt32 = 0
        var size = UInt32(MemoryLayout<UInt32>.size)
        return AudioObjectGetPropertyData(object, &address, 0, nil, &size, &value) == noErr
            && value > 0
    }

    @available(macOS 14.2, *)
    private static func bundleID(_ object: AudioObjectID) -> String? {
        var address = address(kAudioProcessPropertyBundleID)
        var value: Unmanaged<CFString>?
        var size = UInt32(MemoryLayout<Unmanaged<CFString>?>.size)
        guard AudioObjectGetPropertyData(object, &address, 0, nil, &size, &value) == noErr else {
            return nil
        }
        return value?.takeRetainedValue() as String?
    }
}
