import ArgumentParser
import RecallKit

/// `recall login-item status|enable|disable`: whether Recall.app opens when
/// you log in.
///
/// It only works for the `recall` inside Recall.app (the one install.sh
/// links into ~/.local/bin), because macOS ties the login item to the app
/// bundle the program sits in.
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
