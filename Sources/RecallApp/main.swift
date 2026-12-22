import AppKit
import RecallKit

FunnelDriver.runWorkerIfNeeded()
if let answer = PermissionEntry.runCheckIfNeeded() {
    print(answer)
    exit(EXIT_SUCCESS)
}

guard VerificationLaunch.current != nil else { exit(EXIT_FAILURE) }

_ = MenuState.runningBuild
let app = NSApplication.shared
app.setActivationPolicy(.accessory)
if let launch = DownloadLaunch.location(
    info: Bundle.main.infoDictionary ?? [:],
    bundle: Bundle.main.bundleURL
) {
    DownloadAdvice.current().show(for: launch)
    exit(EXIT_SUCCESS)
}

let appDelegate = AppDelegate()
app.delegate = appDelegate
app.run()
