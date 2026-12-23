import CoreAudio
import Darwin
import Foundation

public final class CoreAudioOutputWatch: AudioOutputWatch, @unchecked Sendable {
    private let lock = NSLock()
    private let syncLock = NSLock()
    private let queue = DispatchQueue(label: "io.github.harsha0912.recall.audio-output")
    private var onChange: (@Sendable (AudioOutputEvent) -> Void)?
    private var listListener: AudioPropertyListener?
    private var objects: [AudioObjectID: Watched] = [:]

    private struct Watched {
        var processID: Int32
        var ancestors: [Int32]
        var bundleID: String
        var listener: AudioPropertyListener?
    }

    public init() {}

    deinit {
        stop()
    }

    public static var isAvailable: Bool {
        var list = Self.address(kAudioHardwarePropertyProcessObjectList)
        return AudioObjectHasProperty(AudioObjectID(kAudioObjectSystemObject), &list)
    }

    public func start(onChange: @escaping @Sendable (AudioOutputEvent) -> Void) -> Bool {
        stop()
        guard Self.isAvailable else { return false }
        let listener = AudioPropertyListener(
            objectID: AudioObjectID(kAudioObjectSystemObject),
            selector: kAudioHardwarePropertyProcessObjectList,
            queue: queue
        ) { [weak self] in
            self?.syncList()
            self?.changed(.list)
        }
        guard let listener else { return false }
        lock.withLock {
            self.onChange = onChange
            listListener = listener
        }
        syncList()
        return true
    }

    public func stop() {
        let (listener, watched) = lock.withLock {
            defer {
                onChange = nil
                listListener = nil
                objects = [:]
            }
            return (listListener, objects)
        }
        listener?.remove()
        for object in watched.values {
            object.listener?.remove()
        }
    }

    public func processes() -> [AudioProcess]? {
        guard let current = syncList() else { return nil }
        let watched = lock.withLock { objects }
        return current.compactMap { objectID in
            guard let object = watched[objectID] else { return nil }
            return AudioProcess(
                objectID: objectID,
                processID: object.processID,
                parentProcessID: object.ancestors.first ?? 0,
                ancestorProcessIDs: Array(object.ancestors.dropFirst()),
                bundleID: object.bundleID,
                isRunningOutput: Self.isRunningOutput(objectID) ?? true,
                watched: object.listener != nil
            )
        }
    }

    private func changed(_ event: AudioOutputEvent) {
        lock.withLock { onChange }?(event)
    }

    @discardableResult
    private func syncList() -> [AudioObjectID]? {
        syncLock.lock()
        defer { syncLock.unlock() }
        guard let current = Self.processObjectIDs() else { return nil }
        let (known, running) = lock.withLock { (objects, listListener != nil) }
        guard running else { return nil }
        let wanted = Set(current)
        for objectID in current where known[objectID] == nil {
            let processID = Self.processID(of: objectID) ?? 0
            let listener = AudioPropertyListener(
                objectID: objectID,
                selector: kAudioProcessPropertyIsRunningOutput,
                queue: queue
            ) { [weak self] in
                self?.changed(.output(objectID: objectID))
            }
            let object = Watched(
                processID: processID,
                ancestors: Self.ancestors(of: processID),
                bundleID: Self.bundleID(of: objectID) ?? "",
                listener: listener
            )
            lock.withLock { objects[objectID] = object }
        }
        let gone = lock.withLock {
            let gone = objects.filter { !wanted.contains($0.key) }
            for objectID in gone.keys { objects[objectID] = nil }
            return gone
        }
        for object in gone.values {
            object.listener?.remove()
        }
        return current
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

    private static func processObjectIDs() -> [AudioObjectID]? {
        var list = address(kAudioHardwarePropertyProcessObjectList)
        let system = AudioObjectID(kAudioObjectSystemObject)
        var size: UInt32 = 0
        guard AudioObjectGetPropertyDataSize(system, &list, 0, nil, &size) == noErr else {
            return nil
        }
        var ids = [AudioObjectID](
            repeating: 0,
            count: Int(size) / MemoryLayout<AudioObjectID>.size
        )
        guard AudioObjectGetPropertyData(system, &list, 0, nil, &size, &ids) == noErr else {
            return nil
        }
        return Array(ids.prefix(Int(size) / MemoryLayout<AudioObjectID>.size))
    }

    private static func processID(of objectID: AudioObjectID) -> Int32? {
        var pid = address(kAudioProcessPropertyPID)
        var value: pid_t = 0
        var size = UInt32(MemoryLayout<pid_t>.size)
        guard AudioObjectGetPropertyData(objectID, &pid, 0, nil, &size, &value) == noErr else {
            return nil
        }
        return value
    }

    private static func isRunningOutput(_ objectID: AudioObjectID) -> Bool? {
        var output = address(kAudioProcessPropertyIsRunningOutput)
        var value: UInt32 = 0
        var size = UInt32(MemoryLayout<UInt32>.size)
        guard AudioObjectGetPropertyData(objectID, &output, 0, nil, &size, &value) == noErr
        else {
            return nil
        }
        return value != 0
    }

    private static func bundleID(of objectID: AudioObjectID) -> String? {
        var bundle = address(kAudioProcessPropertyBundleID)
        var value: Unmanaged<CFString>?
        var size = UInt32(MemoryLayout<Unmanaged<CFString>?>.size)
        guard AudioObjectGetPropertyData(objectID, &bundle, 0, nil, &size, &value) == noErr,
            let value
        else {
            return nil
        }
        return value.takeRetainedValue() as String
    }

    private static func ancestors(of processID: Int32) -> [Int32] {
        var chain: [Int32] = []
        var current = processID
        while current > 1, chain.count < 16 {
            var info = proc_bsdinfo()
            let size = Int32(MemoryLayout<proc_bsdinfo>.size)
            guard proc_pidinfo(current, PROC_PIDTBSDINFO, 0, &info, size) == size else { break }
            current = Int32(bitPattern: info.pbi_ppid)
            guard !chain.contains(current) else { break }
            chain.append(current)
        }
        return chain
    }
}
