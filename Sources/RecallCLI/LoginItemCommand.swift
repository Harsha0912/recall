import ArgumentParser
import Foundation
import RecallKit

struct LoginItemCommand: ParsableCommand {
    static let configuration = CommandConfiguration(
        commandName: "login-item",
        abstract: "Show, turn on or turn off starting Recall.app at login."
    )

    enum Action: String, ExpressibleByArgument, CaseIterable {
        case status, enable, disable
    }

    @OptionGroup var data: DataOptions

    @Argument(help: "status, enable or disable.")
    var action: Action = .status

    func run() throws {
        let loginItem = LoginItem.system
        let status: LoginItemStatus
        switch action {
        case .status:
            status = loginItem.status
        case .enable:
            status = try loginItem.setEnabled(true)
        case .disable:
            status = try loginItem.setEnabled(false)
        }
        let running = try? AppStatusFile.read(in: data.directory)
        let lines = LoginItemReport.lines(
            status: status,
            thisCopy: LoginItemReport.appBundlePath(),
            runningCopy: running.flatMap { $0.isStale() ? nil : $0.appPath }
        )
        for line in lines {
            print(line)
        }
        if status == .notFound {
            throw ExitCode.failure
        }
    }

}
