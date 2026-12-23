import CoreAudio
import Foundation
import os

final class AudioPropertyListener: Sendable {
    private struct Entry: Sendable {
        let queue: DispatchQueue
        let action: @Sendable () -> Void
    }

    private struct Entries: Sendable {
        var nextID: UInt = 1
        var active: [UInt: Entry] = [:]
    }

    private static let entries = OSAllocatedUnfairLock(initialState: Entries())

    private static let changed: AudioObjectPropertyListenerProc = { _, _, _, client in
        let id = UInt(bitPattern: client)
        guard let entry = entries.withLock({ $0.active[id] }) else { return noErr }
        entry.queue.async(execute: entry.action)
        return noErr
    }

    private let objectID: AudioObjectID
    private let selector: AudioObjectPropertySelector
    private let id: UInt

    init?(
        objectID: AudioObjectID,
        selector: AudioObjectPropertySelector,
        queue: DispatchQueue,
        action: @escaping @Sendable () -> Void
    ) {
        self.objectID = objectID
        self.selector = selector
        let id = Self.entries.withLock { entries in
            let id = entries.nextID
            entries.nextID += 1
            entries.active[id] = Entry(queue: queue, action: action)
            return id
        }
        self.id = id
        var address = Self.address(selector)
        let status = AudioObjectAddPropertyListener(
            objectID,
            &address,
            Self.changed,
            UnsafeMutableRawPointer(bitPattern: id)
        )
        guard status == noErr else {
            Self.entries.withLock { $0.active[id] = nil }
            return nil
        }
    }

    deinit {
        remove()
    }

    func remove() {
        guard Self.entries.withLock({ $0.active.removeValue(forKey: id) }) != nil else { return }
        var address = Self.address(selector)
        AudioObjectRemovePropertyListener(
            objectID,
            &address,
            Self.changed,
            UnsafeMutableRawPointer(bitPattern: id)
        )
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
}
