import AppKit

extension NSButton {
    static var showsDestructiveInRed: Bool {
        if #available(macOS 26, *) { return false }
        return true
    }

    func markDestructive() {
        hasDestructiveAction = Self.showsDestructiveInRed
    }
}
