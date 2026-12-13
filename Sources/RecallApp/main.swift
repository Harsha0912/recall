import AppKit
import RecallKit

guard VerificationLaunch.current != nil else { exit(EXIT_FAILURE) }

let app = NSApplication.shared
let appDelegate = AppDelegate()
app.delegate = appDelegate
app.setActivationPolicy(.accessory)
app.run()
