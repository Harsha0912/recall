import Foundation
import RecallCore
import RecallKit
import RecallServer
import RecallStorage
import Testing

@testable import RecallCLI

@Test func updateHealthProbesReadTheRealTimelineAndMCPHandler() throws {
    let folder = FileManager.default.temporaryDirectory
        .appendingPathComponent("recall-update-probe-\(UUID().uuidString)", isDirectory: true)
    defer { try? FileManager.default.removeItem(at: folder) }
    let database = try RecallDatabase.open(in: folder, keyStore: InMemoryKeyStore())
    let queries = RecallQueries(
        database: database,
        searcher: ServiceSearch(database: database, engine: nil),
        control: RecordingControl(dataDirectory: folder),
        dataDirectory: folder
    )
    let probes = UpdateCommand.probes { queries }
    let capture = Date().addingTimeInterval(-120).rounded()
    #expect(probes.search(capture) == .pending)
    try database.moments.insert(
        Moment(
            timestamp: capture.addingTimeInterval(1),
            appName: "Fixture",
            bundleID: "example.fixture",
            windowTitle: "Synthetic window",
            text: "synthetic text",
            source: .accessibility
        )
    )
    #expect(probes.search(capture) == .passed)
    #expect(probes.search(capture.addingTimeInterval(60)) == .pending)
    #expect(probes.mcp() == .passed)
    let missing = UpdateCommand.probes { nil }
    #expect(missing.search(capture) == .pending && missing.mcp() == .pending)
    let unreadable = UpdateCommand.probes { throw CocoaError(.fileReadNoPermission) }
    #expect(unreadable.search(capture) == .pending && unreadable.mcp() == .pending)
}

@Test func updateCommandIsRegisteredBesideTheOtherCommands() {
    let names = RecallCommand.configuration.subcommands.compactMap {
        $0.configuration.commandName
    }
    #expect(names.filter { $0 == "update" }.count == 1)
    #expect(names.contains("visual") && names.contains("debug") && names.contains("version"))
}

extension Date {
    fileprivate func rounded() -> Date {
        Date(timeIntervalSince1970: timeIntervalSince1970.rounded(.down))
    }
}
