import Foundation
import RecallCore

enum ControlAction: Equatable {
    case pause
    case resume
    case togglePause
    case pauseFor(minutes: Int)
    case toggleCallMode
    case toggleVisualRecord
}

enum MenuAction: Equatable {
    case control(ControlAction)
    case deleteLast(minutes: Int)
    case openAIApps
    case browserAudioSettings
    case requestPermissions
    case openAccessibilitySettings
    case openDataFolder
    case openSearchPage
    case copyContext
    case pinFrontWindow
    case hideFromClaude(FrontApp)
    case toggleLocalServer
    case toggleGoogleDrive
    case signInToGoogleDrive
    case updateNow(UUID)
    case connectClaude
    case retry
    case quit
}

struct FrontApp: Equatable {
    var name: String
    var bundleID: String
}

enum MenuEntry: Equatable {
    case info(String)
    case button(MenuButton)
    case separator
    case loginItem
    case submenu(String, [MenuEntry])
}

struct MenuButton: Equatable {
    var title: String
    var action: MenuAction
    var isChecked = false
    var isEnabled = true
    var shortcut: HotKeyCombo?
}
