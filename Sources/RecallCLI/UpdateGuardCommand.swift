import ArgumentParser
import Foundation
import RecallKit
import RecallStorage

struct UpdateGuardCommand: ParsableCommand {
    static let configuration = CommandConfiguration(
        commandName: "update-guard",
        abstract: "Watch the first start after an update and put the previous version back.",
        shouldDisplay: false
    )

    @Argument var code: String
    @OptionGroup var data: DataOptions

    func run() throws {
        let directory = data.directory
        guard let code = Data(base64Encoded: code) else { throw ExitCode.failure }
        try ProcessLock.updateGuard.held(in: directory, timeout: 5) {
            _ = try UpdateWayBackGuard(dataDirectory: directory).run(expecting: code)
        }
    }
}
