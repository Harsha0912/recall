import AppKit

// A menu bar app has no Dock icon and no main window. The `.accessory`
// policy does that, the same as LSUIElement in an Info.plist.
let app = NSApplication.shared
let appDelegate = AppDelegate()
app.delegate = appDelegate
app.setActivationPolicy(.accessory)
app.run()
