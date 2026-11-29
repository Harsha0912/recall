import Foundation

/// One keyboard shortcut, such as Control-Option-Command-R, read from text
/// like `"ctrl+opt+cmd+R"`.
///
/// It lives in RecallCore, away from AppKit and Carbon, so `config.json` can
/// be checked and tested anywhere. The app turns it into a real hot key.
public struct HotKeyCombo: Equatable, Hashable, Sendable {
    /// One uppercase letter or digit.
    public var key: String
    public var control: Bool
    public var option: Bool
    public var command: Bool
    public var shift: Bool

    /// Reads text like `"ctrl+opt+cmd+R"`. Case and spaces do not matter.
    ///
    /// Returns nil unless the text ends with one letter or digit and has at
    /// least one of Control, Option or Command. Shift alone is not enough,
    /// because Shift-R is just a capital R and would stop you typing it.
    public init?(parsing text: String) {
        let parts = text.split(separator: "+").map {
            $0.trimmingCharacters(in: .whitespaces).lowercased()
        }
        guard let last = parts.last, parts.count > 1 else { return nil }
        key = last.uppercased()
        control = false
        option = false
        command = false
        shift = false
        for modifier in parts.dropLast() {
            switch modifier {
            case "ctrl", "control": control = true
            case "opt", "option", "alt": option = true
            case "cmd", "command": command = true
            case "shift": shift = true
            default: return nil
            }
        }
        guard Self.keyCodes[key] != nil, control || option || command else { return nil }
    }

    /// The macOS virtual key code for `key` (the `kVK_ANSI_` numbers from
    /// Carbon's Events.h). Codes follow the keyboard layout, not the alphabet.
    public var keyCode: UInt32 {
        Self.keyCodes[key] ?? 0
    }

    /// The way macOS menus show it, such as "⌃⌥⌘R".
    public var symbols: String {
        (control ? "⌃" : "") + (option ? "⌥" : "") + (shift ? "⇧" : "") + (command ? "⌘" : "")
            + key
    }

    /// The way `config.json` writes it, such as "ctrl+opt+cmd+R".
    public var text: String {
        let modifiers = [
            control ? "ctrl" : nil, option ? "opt" : nil, shift ? "shift" : nil,
            command ? "cmd" : nil,
        ]
        return (modifiers.compactMap { $0 } + [key]).joined(separator: "+")
    }

    static let keyCodes: [String: UInt32] = [
        "A": 0x00, "S": 0x01, "D": 0x02, "F": 0x03, "H": 0x04, "G": 0x05, "Z": 0x06,
        "X": 0x07, "C": 0x08, "V": 0x09, "B": 0x0B, "Q": 0x0C, "W": 0x0D, "E": 0x0E,
        "R": 0x0F, "Y": 0x10, "T": 0x11, "1": 0x12, "2": 0x13, "3": 0x14, "4": 0x15,
        "6": 0x16, "5": 0x17, "9": 0x19, "7": 0x1A, "8": 0x1C, "0": 0x1D, "O": 0x1F,
        "U": 0x20, "I": 0x22, "P": 0x23, "L": 0x25, "J": 0x26, "K": 0x28, "N": 0x2D,
        "M": 0x2E,
    ]
}
