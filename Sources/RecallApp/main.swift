import AppKit
import OSLog
import RecallKit
import RecallStorage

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

if !DatabaseLibrary.endProcessBeforeItsShutdown() {
    Logger(subsystem: "io.github.harsha0912.recall", category: "database")
        .error("cannot end before the database library shuts down")
}
let appDelegate = AppDelegate()
app.delegate = appDelegate
app.run()
