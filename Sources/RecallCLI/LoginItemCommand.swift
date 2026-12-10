import ArgumentParser
import RecallKit

struct LoginItemCommand: ParsableCommand {
    static let configuration = CommandConfiguration(
        commandName: "login-item",
        abstract: "Show, turn on or turn off starting Recall.app at login."
    )

    enum Action: String, ExpressibleByArgument, CaseIterable {
        case status, enable, disable
    }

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
        print("\(status.rawValue): \(LoginItem.describe(status))")
        if status == .notFound {
            throw ExitCode.failure
        }
    }
}
