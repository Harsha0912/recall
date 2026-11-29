import ArgumentParser
import Foundation
import RecallCore
import RecallKit

/// `recall config path` and `recall config show`.
struct ConfigCommand: ParsableCommand {
    static let configuration = CommandConfiguration(
        commandName: "config",
        abstract: "Find and check config.json, where you add your own apps and sites to skip.",
        subcommands: [PathCommand.self, ShowCommand.self]
    )

    /// Prints where `config.json` lives, whether or not it exists yet.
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

    /// Prints the settings Recall runs with: the defaults plus the file.
    struct ShowCommand: ParsableCommand {
        static let configuration = CommandConfiguration(
            commandName: "show",
            abstract: "Print the settings in effect, defaults plus config.json."
        )

        @OptionGroup var data: DataOptions

        func run() throws {
            let fileURL = ConfigFile.url(in: data.directory)
            let exists = FileManager.default.fileExists(atPath: fileURL.path)
            print("Config file:   \(fileURL.path)\(exists ? "" : " (not found, using defaults)")")

            let config = try ConfigFile.load(dataDirectory: data.directory)
            print("Capture every: \(config.captureInterval) s")
            let hardware = HardwareTier.current()
            let tier = config.transcriptionTier.resolved(for: hardware)
            print("Tier:          \(tier.rawValue) (setting \(config.transcriptionTier.rawValue))")
            let visual = VisualRecordPolicy.resolve(config: config, hardware: hardware)
            let retention = RetentionPolicy.resolve(config: config, hardware: hardware)
            print(
                "Visual record: \(visual.enabled ? "on" : "off"), scale \(visual.resolutionScale), "
                    + "up to \(visual.maxFramesPerSecond) frames/s, kept \(retention.videoDays) days"
            )
            print("Audio:         kept \(retention.audioDays) days. Text is kept forever.")
            print("Skipped apps:")
            for bundleID in config.exclusions.bundleIDs.sorted() {
                print("  \(bundleID)")
            }
            print("Skipped sites (and their subdomains):")
            for host in config.exclusions.hosts {
                print("  \(host)")
            }
            print("Private window title words:")
            for marker in config.exclusions.privateWindowMarkers {
                print("  \(marker)")
            }
        }
    }
}
