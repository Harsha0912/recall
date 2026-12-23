import AppKit
import RecallKit
import RecallStorage
import Testing

@testable import RecallApp

@MainActor @Test func onlyTryAgainRetriesAndCopyingKeepsTheQuestionOpen() {
    let period = DeletionPeriod(minutes: 15)
    let pasteboard = NSPasteboard(name: NSPasteboard.Name("recall-test-\(UUID().uuidString)"))
    defer { pasteboard.releaseGlobally() }
    func answer(_ answers: [NSApplication.ModalResponse]) -> (retries: Bool, asked: Int) {
        var asked = 0
        let retries = DeleteDialogs.wantsRetry(
            of: period,
            after: CocoaError(.fileWriteOutOfSpace),
            pasteboard: pasteboard
        ) { alert in
            #expect(alert.buttons.map(\.title) == ["OK", "Copy Details", "Try Again"])
            #expect(alert.buttons.map(\.hasDestructiveAction) == [false, false, true])
            #expect(alert.informativeText.contains("recordings of Recall’s own windows go up to"))
            defer { asked += 1 }
            return answers[asked]
        }
        return (retries, asked)
    }
    #expect(answer([.alertFirstButtonReturn]) == (false, 1))
    #expect(answer([.abort]) == (false, 1))
    #expect(answer([.alertThirdButtonReturn]) == (true, 1))
    #expect(pasteboard.string(forType: .string) == nil)
    #expect(answer([.alertSecondButtonReturn, .alertThirdButtonReturn]) == (true, 2))
    #expect(pasteboard.string(forType: .string)?.contains(DeleteDialogs.problemTitle) == true)
}

@MainActor @Test func aDeletionToTryAgainOrWithAKeptPageLeavesTheKeyboardAlone() {
    let place = AskedWindow.Place(app: .current, windows: [])
    for answer in [true, false] {
        var takes: [Bool] = []
        let retries = DeleteDialogs.wantsRetry(
            of: DeletionPeriod(minutes: 15),
            after: CocoaError(.fileWriteOutOfSpace),
            askedFrom: place
        ) { _, takesKeyboard, _ in
            takes.append(takesKeyboard)
            return answer
        }
        #expect(retries == answer)
        #expect(takes == [false])
    }
    var records = DeletedRecords(moments: 3, purged: true)
    records.mayHaveKeptOpenPage = true
    var takes: [Bool] = []
    let report = DeletionReport(records: records)
    DeleteDialogs.showResult(report, askedFrom: place) { _, takesKeyboard, _ in
        takes.append(takesKeyboard)
    }
    #expect(takes == [false])
}
