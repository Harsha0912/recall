import ArgumentParser
import Foundation
import Testing

@testable import RecallCLI

@Test func theCommandIsListedWithItsRequestRule() throws {
    let help = UpdateNowCommand.helpMessage(columns: 400)
    #expect(help.contains("only when the person using this Mac asks for it"))
    #expect(help.contains("confirms that it is signed for updates and that its library is open"))
    #expect(help.contains("--follow"))
    #expect(help.contains("never starts one"))
    #expect(try UpdateNowCommand.parse(["--cancel"]).cancel)
    #expect(try UpdateNowCommand.parse(["--follow"]).follow)
    #expect(try UpdateNowCommand.parse([]).wait == 600)
    #expect(throws: (any Error).self) { try UpdateNowCommand.parse(["--cancel", "--follow"]) }
}

@Test(arguments: [
    "Sources/RecallCLI/UpdateNowCommand.swift", "Sources/RecallKit/UpdateNowClient.swift",
])
func theCommandNeverOpensTheLibraryOrTheKeychainItself(file: String) throws {
    let source = try String(
        contentsOf: URL(fileURLWithPath: #filePath)
            .deletingLastPathComponent().deletingLastPathComponent().deletingLastPathComponent()
            .appendingPathComponent(file),
        encoding: .utf8
    )
    for forbidden in [
        "RecallStorage", "RecallKeychain", "RecallServer", "ServerSetup", "KeyStore",
        "RecallDatabase", "SecItem", "RecordingState", ".update {", ".write(",
    ] {
        #expect(!source.contains(forbidden))
    }
}
