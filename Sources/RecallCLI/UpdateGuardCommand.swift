import ArgumentParser
import Foundation
import OSLog
import RecallKit
import RecallStorage

struct UpdateGuardCommand: ParsableCommand {
    static let configuration = CommandConfiguration(
        commandName: "update-guard",
        abstract: "Watch the first start after an update and put the previous version back.",
        shouldDisplay: false
    )

    @Argument var code: String

    func run() throws {
        let logger = Logger(subsystem: "io.github.harsha0912.recall", category: "update-guard")
        guard let directory = UpdateWayBackGuard.dataDirectory(),
            let code = Data(base64Encoded: code)
        else {
            logger.error("the update guard refused to start")
            throw ExitCode.failure
        }
        do {
            try ProcessLock.updateGuard.held(in: directory, timeout: 5) {
                logger.log("the update guard is watching")
                let result = try UpdateWayBackGuard(dataDirectory: directory).run(expecting: code)
                let ending = result?.outcome.rawValue ?? "nothing to undo"
                logger.log("the update guard is done: \(ending, privacy: .public)")
            }
        } catch {
            logger.error("the update guard stopped: \(String(describing: error), privacy: .public)")
            throw ExitCode.failure
        }
    }
}
