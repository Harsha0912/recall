import ArgumentParser
import RecallKit
import RecallStorage

struct UpdateGuardCommand: ParsableCommand {
    static let configuration = CommandConfiguration(
        commandName: "update-guard",
        abstract: "Watch the first start after an update and put the previous version back.",
        shouldDisplay: false
    )

    @OptionGroup var data: DataOptions

    func run() throws {
        let directory = data.directory
        try ProcessLock.updateGuard.held(in: directory, timeout: 5) {
            _ = try UpdateWayBackGuard(dataDirectory: directory).run()
        }
    }
}
