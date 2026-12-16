import AppKit
import RecallKit
import RecallStorage
import Testing

@testable import RecallApp

@MainActor @Test(arguments: MenuModel.deleteChoices)
func deletionWarnsAboutWholeRecordingsAndOlderBackups(minutes: Int) {
    let alert = DeleteDialogs.confirmationAlert(minutes: minutes)
    #expect(alert.messageText == "Delete the last \(RecentDuration.phrase(minutes: minutes))?")
    #expect(alert.informativeText.contains("pins"))
    #expect(alert.informativeText.contains("deleted whole"))
    #expect(alert.informativeText.contains("local database backups made before upgrades"))
    #expect(alert.informativeText.contains("older than this period"))
    #expect(alert.buttons.map(\.title) == ["Cancel", "Delete"])
    #expect(alert.buttons.last?.hasDestructiveAction == true)
}

@MainActor @Test func deletingRequiresAnExplicitConfirmationForTheSelectedDuration() {
    for response in [
        NSApplication.ModalResponse.alertFirstButtonReturn, .alertThirdButtonReturn, .abort, .stop,
    ] {
        let confirmed = DeleteDialogs.confirm(minutes: 5, isCurrent: { true }) { _ in response }
        #expect(!confirmed)
    }
    var asked: [Int] = []
    let confirmed = DeleteDialogs.confirm(minutes: 15, isCurrent: { true }) { minutes in
        asked.append(minutes)
        return .alertSecondButtonReturn
    }
    #expect(confirmed)
    #expect(asked == [15])
}

@MainActor @Test func anUnavailableSessionNeverPromptsForDeletion() {
    var asked = false
    let confirmed = DeleteDialogs.confirm(minutes: 5, isCurrent: { false }) { _ in
        asked = true
        return .alertSecondButtonReturn
    }
    #expect(!asked)
    #expect(!confirmed)
}

@MainActor @Test func aSessionEndingDuringConfirmationCancelsDeletion() {
    var available = true
    let confirmed = DeleteDialogs.confirm(minutes: 5, isCurrent: { available }) { _ in
        available = false
        return .alertSecondButtonReturn
    }
    #expect(!confirmed)
}

@MainActor @Test func replacingTheDatabaseDuringConfirmationCancelsDeletion() throws {
    let folder = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
    try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: false)
    defer { try? FileManager.default.removeItem(at: folder) }
    let file = folder.appendingPathComponent(RecallDatabase.fileName)
    try Data([1]).write(to: file)
    let watch = try #require(DatabaseFileWatch(dataDirectory: folder))
    let confirmed = DeleteDialogs.confirm(minutes: 5, isCurrent: watch.isStillThere) { _ in
        do {
            try Data([2]).write(to: file, options: .atomic)
        } catch {
            Issue.record(error)
        }
        return .alertSecondButtonReturn
    }
    #expect(!watch.isStillThere())
    #expect(!confirmed)
    #expect(try Data(contentsOf: file) == Data([2]))
}
