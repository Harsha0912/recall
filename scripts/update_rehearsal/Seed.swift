import ArgumentParser
import CryptoKit
import Foundation
import RecallCore
import RecallKit
import RecallStorage

struct RehearsalCommand: ParsableCommand {
    static let configuration = CommandConfiguration(commandName: "rehearsal", shouldDisplay: false)

    @OptionGroup var data: DataOptions
    @Option var seed = 0

    func run() throws {
        guard let database = try RecallDatabase.openExisting(in: data.directory) else {
            print("none")
            throw ExitCode.failure
        }
        let start = Date(timeIntervalSince1970: 1_797_000_000)
        for index in 0..<seed {
            try database.moments.insert(
                Moment(
                    timestamp: start.addingTimeInterval(Double(index) * 60),
                    appName: "Sample",
                    bundleID: "com.example.sample",
                    windowTitle: "Page \(index)",
                    text: "Generated line \(index) about harbor lanterns",
                    source: .accessibility
                )
            )
        }
        let page = try database.moments.moments(from: start, to: start.addingTimeInterval(1e6))
        let joined = page.map { "\($0.id)|\($0.timestamp.timeIntervalSince1970)|\($0.text)" }
            .sorted().joined(separator: "\n")
        let hash = SHA256.hash(data: Data(joined.utf8)).map { String(format: "%02x", $0) }
        print("\(page.count) \(hash.joined().prefix(16)) schema \(try database.schemaVersion())")
    }
}
