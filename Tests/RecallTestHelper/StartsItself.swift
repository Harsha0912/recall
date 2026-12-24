import Foundation

func startItselfIfAsked(_ arguments: [String]) {
    guard arguments.count == 2 else { return }
    switch arguments[1] {
    case "start-itself", "start-itself-stubborn":
        let child = Process()
        child.executableURL = URL(fileURLWithPath: arguments[0])
        child.arguments = [
            arguments[1] == "start-itself" ? "wait-for-input" : "wait-stubbornly"
        ]
        guard (try? child.run()) != nil else { exit(1) }
        if arguments[1] == "start-itself" { report(child.processIdentifier) }
        waitForInput()
        child.waitUntilExit()
        exit(0)
    case "wait-for-input":
        waitForInput()
        exit(0)
    case "wait-stubbornly":
        signal(SIGTERM, SIG_IGN)
        report(getpid())
        waitForInput()
        exit(0)
    default: return
    }
}

private func report(_ pid: Int32) {
    print(pid)
    fflush(stdout)
}

private func waitForInput() {
    _ = try? FileHandle.standardInput.readToEnd()
}
