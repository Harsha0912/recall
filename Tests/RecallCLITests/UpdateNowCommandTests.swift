import ArgumentParser
import Foundation
import Testing

@testable import RecallCLI

@Test func theCommandIsListedWithItsRequestRule() throws {
    let help = UpdateNowCommand.helpMessage(columns: 400)
    #expect(help.contains("only when the person using this Mac asks for it"))
    #expect(help.contains("confirms that it is signed for updates and that its library is open"))
    #expect(try UpdateNowCommand.parse(["--cancel"]).cancel)
    #expect(try UpdateNowCommand.parse([]).wait == 600)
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
        "RecallDatabase", "SecItem",
    ] {
        #expect(!source.contains(forbidden))
    }
}
