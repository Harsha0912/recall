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
        let id = UInt32(actions.count + 1)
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
        guard status == noErr, reference != nil else { throw Failure.failed(status) }
        actions[id] = action
    }

    fileprivate static func pressed(_ key: EventHotKeyID) -> OSStatus {
        guard key.signature == signature, let action = current?.actions[key.id] else {
            return OSStatus(eventNotHandledErr)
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
