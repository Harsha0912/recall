import RecallCore

/// A change to the switches in `control.json`. `AppController` handles
/// these without AppKit, so tests can run them.
enum ControlAction: Equatable {
    case pause
    case resume
    /// Pause when recording, resume when paused. The hot key sends this.
    case togglePause
    /// Pause now and resume on its own after this many minutes.
    case pauseFor(minutes: Int)
    case toggleCallMode
    case toggleVisualRecord
}

/// Something a menu item asks for.
enum MenuAction: Equatable {
    case control(ControlAction)
    /// Asks first, then deletes everything from the last few minutes.
    case deleteLast(minutes: Int)
    case requestPermissions
    case openAccessibilitySettings
    case openDataFolder
    case retry
    case quit
}

/// One line of the menu, before AppKit turns it into an `NSMenuItem`.
enum MenuEntry: Equatable {
    /// Grey text that cannot be clicked.
    case info(String)
    case button(MenuButton)
    case separator
    /// "Start at login", which reads and changes its own state
    /// (`LoginItemMenuItem`).
    case loginItem
}

/// A clickable menu line.
struct MenuButton: Equatable {
    var title: String
    var action: MenuAction
    var isChecked = false
    var isEnabled = true
    /// Shown at the right of the item. The real hot key works in any app.
    var shortcut: HotKeyCombo?
}
