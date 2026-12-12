import ArgumentParser
import Foundation
import RecallCore
import RecallKit

struct ConfigCommand: ParsableCommand {
    static let configuration = CommandConfiguration(
        commandName: "config",
        abstract: "Find and check config.json, where you add your own apps and sites to skip.",
        subcommands: [PathCommand.self, ShowCommand.self]
    )

    struct PathCommand: ParsableCommand {
        static let configuration = CommandConfiguration(
            commandName: "path",
            abstract: "Print the path of config.json."
        )

        @OptionGroup var data: DataOptions

        func run() {
            print(ConfigFile.url(in: data.directory).path)
        }
    }

    struct ShowCommand: ParsableCommand {
        static let configuration = CommandConfiguration(
            commandName: "show",
            abstract: "Print the settings in effect, defaults plus config.json."
        )

        @OptionGroup var data: DataOptions

        func run() throws {
            let fileURL = ConfigFile.url(in: data.directory)
            let exists = ConfigFile.exists(in: data.directory)
            print("Config file:   \(fileURL.path)\(exists ? "" : " (not found, using defaults)")")

            let config = try ConfigFile.load(dataDirectory: data.directory)
            for line in ConfigSummary.lines(config: config, hardware: HardwareTier.current()) {
                print(line)
            }
            print("Skipped apps:")
            for bundleID in config.exclusions.bundleIDs.sorted() {
                print("  \(bundleID)")
            }
            print("Skipped sites (and their subdomains):")
            for host in config.exclusions.hosts {
                print("  \(host)")
            }
            print(config.exclusions.privateWindowsLine)
            print("Private window title words:")
            for marker in config.exclusions.privateWindowMarkers {
                print("  \(marker)")
            }
        }
    }
}
