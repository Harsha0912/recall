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
            #expect(
                alert.buttons.map(\.hasDestructiveAction)
                    == [false, false, NSButton.showsDestructiveInRed]
            )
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

@MainActor private final class Answers {
    var takes: [Bool] = []
}

@MainActor @Test func aDeletionToTryAgainOrWithAKeptPageLeavesTheKeyboardAlone() async {
    let place = AskedWindow.Place(app: .current, windows: [])
    for answer in [true, false] {
        let answers = Answers()
        let retries = await DeleteDialogs.wantsRetry(
            of: DeletionPeriod(minutes: 15),
            after: CocoaError(.fileWriteOutOfSpace),
            askedFrom: place
        ) { _, takesKeyboard, _ in
            answers.takes.append(takesKeyboard)
            return answer
        }
        #expect(retries == answer)
        #expect(answers.takes == [false])
    }
    var records = DeletedRecords(moments: 3, purged: true)
    records.mayHaveKeptOpenPage = true
    let answers = Answers()
    let report = DeletionReport(records: records)
    await DeleteDialogs.showResult(report, askedFrom: place) { _, takesKeyboard, _ in
        answers.takes.append(takesKeyboard)
    }
    #expect(answers.takes == [false])
}
