import Carbon.HIToolbox
import RecallCore

/// Keyboard shortcuts that work while any app is in front, such as
/// Control-Option-Command-R to pause.
///
/// It uses Carbon's `RegisterEventHotKey`. That needs no permission at all,
/// and macOS hands Recall only its own key presses. The other choice, an
/// `NSEvent` global monitor, sees every key you type in every app and needs
/// the Accessibility permission to do so, which is more than a pause
/// button should ever see. Carbon is old, but this call is still how macOS
/// apps register global shortcuts.
@MainActor
final class GlobalHotKeys {
    /// Why a shortcut could not be registered.
    enum Failure: Error, Equatable {
        /// Another app already has this shortcut.
        case taken
        case failed(OSStatus)
    }

    /// The one instance Carbon reports presses to. A C callback cannot
    /// capture Swift values, so it finds the instance here.
    private static weak var current: GlobalHotKeys?

    private var handler: EventHandlerRef?
    private var actions: [UInt32: () -> Void] = [:]

    /// Starts listening for hot key presses. Call once.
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

    /// Registers `combo`. `action` runs on the main thread on each press.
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

    /// Runs the action for one press. Called by `globalHotKeyHandler`.
    fileprivate static func pressed(id: UInt32) {
        current?.actions[id]?()
    }

    /// "RCLL", so our hot key events are easy to tell apart in a debugger.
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

/// The C function Carbon calls for each hot key press. Carbon delivers
/// application events on the main thread.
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
    let id = hotKeyID.id
    MainActor.assumeIsolated { GlobalHotKeys.pressed(id: id) }
    return noErr
}
