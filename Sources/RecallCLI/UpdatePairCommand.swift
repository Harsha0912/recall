import ArgumentParser
import Foundation
import RecallKit

extension UpdateCommand {
    static func pair() throws -> UpdatePair {
        try UpdatePair(info: Bundle.main.infoDictionary ?? [:], bundle: Bundle.main.bundleURL)
    }

    struct Candidate: ParsableArguments {
        @Option(
            help: ArgumentHelp("The signed candidate app to follow this build.", valueName: "app")
        )
        var candidate: String

        var url: URL { URL(fileURLWithPath: candidate, isDirectory: true) }
    }

    struct Inspect: ParsableCommand {
        static let configuration = CommandConfiguration(
            commandName: "inspect",
            abstract: "Print both build identities if the candidate can follow this build."
        )

        @OptionGroup var candidate: Candidate

        func run() throws {
            let summary = try UpdateCommand.pair().inspect(candidate: candidate.url)
            print(String(decoding: summary, as: UTF8.self))
        }
    }

    struct Propose: ParsableCommand {
        static let configuration = CommandConfiguration(
            commandName: "propose",
            abstract: "Write the exact unsigned bytes an independent reviewer checks and signs."
        )

        @OptionGroup var candidate: Candidate
        @Option(help: "Minutes from now until the proposal expires, from 1 to 10080.")
        var validMinutes: Int

        func validate() throws {
            guard (1...10_080).contains(validMinutes) else {
                throw ValidationError("--valid-minutes must be from 1 to 10080.")
            }
        }

        func run() throws {
            let bytes = try UpdateCommand.pair().proposal(
                candidate: candidate.url,
                validMinutes: validMinutes
            )
            FileHandle.standardOutput.write(bytes)
        }
    }

    struct Stage: ParsableCommand {
        static let configuration = CommandConfiguration(
            commandName: "stage",
            abstract: "Stage a pair that the reviewer already signed. It starts nothing."
        )

        @OptionGroup var data: DataOptions
        @OptionGroup var candidate: Candidate
        @Option(help: ArgumentHelp("The file `recall update propose` wrote.", valueName: "file"))
        var proposal: String
        @Option(
            help: "The reviewer's Ed25519 signature of that file, in Base64.",
            transform: Stage.decode
        )
        var signature: Data

        static func decode(_ text: String) throws -> Data {
            guard let signature = Data(base64Encoded: text), signature.count == 64 else {
                throw ValidationError("--signature must be a 64-byte Ed25519 signature in Base64.")
            }
            return signature
        }

        func run() throws {
            let staged = try UpdateCommand.pair().stage(
                candidate: candidate.url,
                proposal: URL(fileURLWithPath: proposal),
                signature: signature,
                in: data.directory
            )
            let expiry = ISO8601DateFormatter().string(from: staged.expiresAt)
            print(
                "Staged update to \(staged.candidate.prefix(12)), sequence \(staged.sequence), "
                    + "valid until \(expiry). Nothing was started."
            )
        }
    }
}
