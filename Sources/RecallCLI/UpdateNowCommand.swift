import ArgumentParser
import Foundation
import RecallCore
import RecallKit

struct UpdateNowCommand: ParsableCommand {
    static let configuration = CommandConfiguration(
        commandName: "update-now",
        abstract:
            "Install the newest signed Recall update, then restart Recall after a short notice.",
        discussion: """
            Run this only when the person using this Mac asks for it. The running Recall first \
            confirms that it is signed for updates and that its library is open. It then checks \
            its signed update feed, downloads the update, waits until recording, calls and \
            connected apps are safe and nobody is using the keyboard, shows a 10-second notice \
            and restarts. Other apps stay open. Builds without signed updates explain the next \
            step instead. With --follow it only follows an update that is already running and \
            never starts one.
            """
    )

    @OptionGroup var data: DataOptions

    @Flag(help: "Cancel an update that Recall is checking, downloading or about to install.")
    var cancel = false

    @Flag(help: "Follow an update that is already running. Never starts a new one.")
    var follow = false

    @Option(help: "Seconds to wait for the update to finish before returning.")
    var wait: Double = 600

    func validate() throws {
        guard !(cancel && follow) else {
            throw ValidationError("Choose either --cancel or --follow.")
        }
    }

    func run() throws {
        let client = UpdateNowClient(
            directory: data.directory,
            thisCopy: LoginItemReport.appBundlePath(),
            build: AppBuildStamp(info: Bundle.main.infoDictionary ?? [:])
        )
        let mode: UpdateNowClient.Mode = cancel ? .cancel : follow ? .follow : .update
        let outcome = try client.run(mode, wait: wait) { print($0) }
        guard outcome.succeeded else { throw ExitCode.failure }
    }
}
