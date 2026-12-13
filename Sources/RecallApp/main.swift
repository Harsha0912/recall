import AppKit
import RecallKit

guard VerificationLaunch.allowed() else { exit(EXIT_FAILURE) }

let app = NSApplication.shared
let appDelegate = AppDelegate()
app.delegate = appDelegate
app.setActivationPolicy(.accessory)
app.run()
