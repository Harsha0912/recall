import AppKit

@MainActor
enum HomeMenu {
    static func make() -> NSMenu {
        let quit = item("Quit Recall", #selector(NSApplication.terminate(_:)), "q")
        let close = item("Close Window", #selector(NSWindow.performClose(_:)), "w")
        let edit = [
            item("Cut", #selector(NSText.cut(_:)), "x"),
            item("Copy", #selector(NSText.copy(_:)), "c"),
            item("Paste", #selector(NSText.paste(_:)), "v"),
            item("Select All", #selector(NSText.selectAll(_:)), "a"),
        ]
        let bar = NSMenu()
        bar.addItem(submenu("Recall", [quit]))
        bar.addItem(submenu("File", [close]))
        bar.addItem(submenu("Edit", edit))
        return bar
    }

    private static func submenu(_ title: String, _ items: [NSMenuItem]) -> NSMenuItem {
        let menu = NSMenu(title: title)
        for entry in items {
            menu.addItem(entry)
        }
        let parent = NSMenuItem(title: title, action: nil, keyEquivalent: "")
        parent.submenu = menu
        return parent
    }

    private static func item(_ title: String, _ action: Selector, _ key: String) -> NSMenuItem {
        NSMenuItem(title: title, action: action, keyEquivalent: key)
    }
}
