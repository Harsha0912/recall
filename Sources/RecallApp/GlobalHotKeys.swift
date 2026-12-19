import Carbon.HIToolbox
import RecallCore

@MainActor
final class GlobalHotKeys {
    enum Failure: Error, Equatable {
        case taken
        case failed(OSStatus)
    }

    private static weak var current: GlobalHotKeys?

    private var handler: EventHandlerRef?
    var quickSearchShortcut: QuickSearchShortcut?
    private var nextID: UInt32 = 0
    private var references: [UInt32: EventHotKeyRef] = [:]
    private var keys: [UInt32: HotKeyCombo] = [:]
    private var actions: [UInt32: () -> Void] = [:]

    func install() throws {
        var eventType = EventTypeSpec(
            eventClass: OSType(kEventClassKeyboard),
            eventKind: UInt32(kEventHotKeyPressed)
        )
        let status = InstallEventHandler(
            GetApplicationEventTarget(),
            globalHotKeyHandler,
            1,
            &eventType,
            nil,
            &handler
        )
        guard status == noErr else { throw Failure.failed(status) }
        Self.current = self
    }

    func register(_ combo: HotKeyCombo, action: @escaping () -> Void) throws {
        _ = try registerRemovable(combo, action: action)
    }

    func registerRemovable(_ combo: HotKeyCombo, action: @escaping () -> Void) throws -> () -> Void
    {
        nextID += 1
        let id = nextID
        var reference: EventHotKeyRef?
        let status = RegisterEventHotKey(
            combo.keyCode,
            Self.carbonModifiers(of: combo),
            EventHotKeyID(signature: Self.signature, id: id),
            GetApplicationEventTarget(),
            0,
            &reference
        )
        if status == eventHotKeyExistsErr {
            throw Failure.taken
        }
        guard status == noErr, let reference else { throw Failure.failed(status) }
        actions[id] = action
        keys[id] = combo
        references[id] = reference
        return { [weak self] in
            guard let self, let reference = self.references[id] else { return }
            UnregisterEventHotKey(reference)
            self.references[id] = nil
            self.actions[id] = nil
            self.keys[id] = nil
        }
    }

    fileprivate static func pressed(_ key: EventHotKeyID) -> OSStatus {
        guard key.signature == signature, let action = current?.actions[key.id] else {
            return OSStatus(eventNotHandledErr)
        }
        if let choice = current?.quickSearchShortcut, choice.listening,
            let combo = current?.keys[key.id]
        {
            choice.choose(combo)
            return noErr
        }
        action()
        return noErr
    }

    private static let signature: OSType = 0x5243_4C4C

    private static func carbonModifiers(of combo: HotKeyCombo) -> UInt32 {
        var flags = 0
        if combo.control { flags |= controlKey }
        if combo.option { flags |= optionKey }
        if combo.command { flags |= cmdKey }
        if combo.shift { flags |= shiftKey }
        return UInt32(flags)
    }
}

private func globalHotKeyHandler(
    _: EventHandlerCallRef?,
    event: EventRef?,
    userData _: UnsafeMutableRawPointer?
) -> OSStatus {
    guard let event else { return OSStatus(eventNotHandledErr) }
    var hotKeyID = EventHotKeyID()
    let status = GetEventParameter(
        event,
        EventParamName(kEventParamDirectObject),
        EventParamType(typeEventHotKeyID),
        nil,
        MemoryLayout<EventHotKeyID>.size,
        nil,
        &hotKeyID
    )
    guard status == noErr else { return status }
    let key = hotKeyID
    return MainActor.assumeIsolated { GlobalHotKeys.pressed(key) }
}
