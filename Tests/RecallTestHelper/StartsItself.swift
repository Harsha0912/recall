import Foundation

func startItselfIfAsked(_ arguments: [String]) {
    guard arguments.count == 2 else { return }
    switch arguments[1] {
    case "start-itself":
        let child = Process()
        child.executableURL = URL(fileURLWithPath: arguments[0])
        child.arguments = ["wait-for-input"]
        guard (try? child.run()) != nil else { exit(1) }
        print(child.processIdentifier)
        fflush(stdout)
        waitForInput()
        child.waitUntilExit()
        exit(0)
    case "wait-for-input":
        waitForInput()
        exit(0)
    default: return
    }
}

private func waitForInput() {
    _ = try? FileHandle.standardInput.readToEnd()
}
