import Foundation

public struct HotKeyCombo: Equatable, Hashable, Sendable {
    public var key: String
    public var control: Bool
    public var option: Bool
    public var command: Bool
    public var shift: Bool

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

    package init?(
        keyCode: UInt16,
        control: Bool,
        option: Bool,
        command: Bool,
        shift: Bool
    ) {
        guard control || option || command,
            let name = Self.keyCodes.first(where: { $0.value == UInt32(keyCode) })?.key
        else { return nil }
        key = name
        self.control = control
        self.option = option
        self.command = command
        self.shift = shift
    }

    package var menuKey: String {
        key == "SPACE" ? " " : key.lowercased()
    }

    public var keyCode: UInt32 {
        Self.keyCodes[key] ?? 0
    }

    public var symbols: String {
        (control ? "⌃" : "") + (option ? "⌥" : "") + (shift ? "⇧" : "") + (command ? "⌘" : "")
            + (key == "SPACE" ? "Space" : key)
    }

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
        "M": 0x2E, "SPACE": 0x31,
    ]
}
