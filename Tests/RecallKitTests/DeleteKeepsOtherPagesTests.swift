import Foundation
import RecallCore
import RecallEmbeddings
import RecallScreen
import RecallTestSupport
import Testing

@testable import RecallKit
@testable import RecallStorage

private let now = DeleteRig.now

private func numbered(_ word: String, _ range: Range<Int>) -> String {
    range.map { "\(word) item\($0)" }.joined(separator: "\n")
}

private func filled(_ word: String, _ range: Range<Int>) -> String {
    range.map { "\(word)\($0) " + String(repeating: "x", count: 60) }.joined(separator: "\n")
}

private let contacts = numbered("contact", 0..<30)

@Test(arguments: [2, 3, 8, 25])
func aDayOfChatsInOneWindowLosesOnlyTheOpenChat(messages: Int) throws {
    let rig = try DeleteRig()
    defer { rig.cleanUp() }
    for chat in 0..<120 {
        let said = (0..<messages).map { "chat \(chat) says message \($0) about topic \(chat * 7)" }
        try rig.show(
            contacts + "\n" + said.joined(separator: "\n"),
            title: "Chat",
            app: "Chat",
            at: -30_000 + Double(chat) * 240
        )
    }
    try #require(try rig.database.moments.count() == 120)

    try rig.expectOnlyTheOpenPageGoes()
}

@Test func aDayOfOneLineChatsLosesAtMostOneLineBesidesTheOpenChat() throws {
    let rig = try DeleteRig()
    defer { rig.cleanUp() }
    for chat in 0..<120 {
        try rig.show(
            contacts + "\nchat \(chat) says yes",
            title: "Chat",
            app: "Chat",
            at: -30_000 + Double(chat) * 240
        )
    }
    let before = try rig.texts()

    #expect(try rig.deleter.deleteLast(minutes: 15, now: now).records.moments == 2)
    #expect(try rig.texts() == before.dropLast(2))
}

@Test func aDayOfTerminalOutputLosesOnlyWhatWasOpen() throws {
    let rig = try DeleteRig()
    defer { rig.cleanUp() }
    for run in 0..<120 {
        let output = (0..<(run * 37 % 90)).map { "step \($0) of build \(run) took \(run + $0) ms" }
        try rig.show(
            (["me@mac ~ % make target\(run)"] + output + ["me@mac ~ %"]).joined(separator: "\n"),
            title: "zsh",
            app: "Terminal",
            at: -30_000 + Double(run) * 240
        )
    }
    try #require(try rig.database.moments.count() == 120)

    try rig.expectOnlyTheOpenPageGoes()
}

@Test func aClearedTerminalKeepsTheOutputBeforeIt() throws {
    let rig = try DeleteRig()
    defer { rig.cleanUp() }
    for run in 0..<100 {
        try rig.show(
            "me@mac ~ % make\n" + filled("run\(run)line", 0..<300) + "\nme@mac ~ %",
            title: "zsh",
            app: "Terminal",
            at: -20_000 + Double(run) * 160
        )
        try rig.show("me@mac ~ %", title: "zsh", app: "Terminal", at: -19_920 + Double(run) * 160)
    }

    try rig.expectOnlyTheOpenPageGoes()
}

@Test func outputThatScrolledAllDayLosesAtMostOneEarlierPart() throws {
    let rig = try DeleteRig()
    defer { rig.cleanUp() }
    for second in 0..<800 {
        try rig.show(
            filled("log", (second * 20)..<(second * 20 + 60)),
            title: "tail",
            app: "Terminal",
            at: -26_000 + Double(second) * 30
        )
    }
    let before = try rig.texts()
    try #require(before.count > 40)

    #expect(try rig.deleter.deleteLast(minutes: 15, now: now).records.moments == 2)
    #expect(try rig.texts() == before.dropLast(2))
}

@Test(arguments: [3, 15])
func pagesThatShareOneMenuStayOnceReplaced(ownLines: Int) throws {
    let rig = try DeleteRig()
    defer { rig.cleanUp() }
    let menu = numbered("menu", 0..<200)
    for page in 0..<100 {
        try rig.show(
            menu + "\n" + numbered("page\(page)", 0..<ownLines),
            title: "Page \(page)",
            app: "Browser",
            url: "https://example.com/\(page)",
            at: -30_000 + Double(page) * 240
        )
    }

    try rig.expectOnlyTheOpenPageGoes()
}

@Test(arguments: ["Settings", "Other"])
func shortWindowsThatShareAToolbarLineStay(title: String) throws {
    let rig = try DeleteRig()
    defer { rig.cleanUp() }
    try rig.show("Back Forward Share Search\nwalnut", title: "Settings", at: -2_000)
    try rig.show("Back Forward Share Search\nviolet", title: title, at: -1_800)

    try rig.expectOnlyTheOpenPageGoes()
}

@Test(arguments: [9, 10])
func oneLineEditedInPlaceIsOverlookedFromTenLinesUp(lines: Int) throws {
    let rig = try DeleteRig()
    defer { rig.cleanUp() }
    let shared = filled("shared", 0..<(lines - 1))
    try rig.show(shared + "\nsaved 3:41", at: -2_000)
    try rig.show(shared + "\nsaved 3:42", at: -1_800)

    let report = try rig.deleter.deleteLast(minutes: 15, now: now)

    #expect(report.records.moments == (lines == 10 ? 2 : 1))
}

@Test func aLongLineOfItsOwnKeepsAPage() throws {
    let rig = try DeleteRig()
    defer { rig.cleanUp() }
    let menu = numbered("menu", 0..<40)
    try rig.show(menu + "\n" + String(repeating: "walnut ", count: 20), at: -2_000)
    try rig.show(menu + "\n" + String(repeating: "violet ", count: 20), at: -1_800)

    try rig.expectOnlyTheOpenPageGoes()
}

@Test func aPageThatChangedSlowlyIsComparedOnlyWithTheOpenOne() throws {
    let rig = try DeleteRig()
    defer { rig.cleanUp() }
    for edit in 0..<100 {
        try rig.show(filled("line", edit..<(edit + 40)), at: -10_000 + Double(edit) * 70)
    }

    #expect(try rig.deleter.deleteLast(minutes: 15, now: now).records.moments == 2)
    #expect(try rig.database.moments.count() == 98)
}

@Test func aPageScrolledPastHalfStays() throws {
    let rig = try DeleteRig()
    defer { rig.cleanUp() }
    try rig.show(filled("line", 0..<100), at: -1_500)
    try rig.show(filled("line", 55..<155), at: -1_200)

    try rig.expectOnlyTheOpenPageGoes()
}

@Test func aLongPageLosesThePartThatCouldStillShow() throws {
    let rig = try DeleteRig()
    defer { rig.cleanUp() }
    try rig.show("walnut recipe", title: "Recipe", at: -3_000)
    for step in 0..<12 {
        try rig.show(
            filled("marker", (step * 60)..<(step * 60 + 120)),
            at: -1_200 + Double(step) * 10
        )
    }
    let before = try rig.texts()
    try #require(before.count >= 4)

    let report = try rig.deleter.deleteLast(minutes: 15, now: now)

    #expect(report.records.moments == 2)
    #expect(try rig.texts() == before.dropLast(2))
}

@Test func aVeryLongWindowLosesEveryPartThatWasStillOnScreen() throws {
    let rig = try DeleteRig()
    defer { rig.cleanUp() }
    try rig.show("walnut recipe", title: "Recipe", at: -3_000)
    for step in 0..<8 {
        try rig.show(
            numbered("printed", (step * 3)..<(step * 3 + 1_000)),
            title: "zsh",
            app: "Terminal",
            newestPart: true,
            at: -2_500 + Double(step) * 100
        )
    }
    try #require(try rig.texts().count == 9)

    #expect(try rig.deleter.deleteLast(minutes: 15, now: now).records.moments == 8)
    #expect(try rig.texts() == ["walnut recipe"])
}

@Test func aVeryLongWindowKeepsThePartsThatHadScrolledAway() throws {
    let rig = try DeleteRig()
    defer { rig.cleanUp() }
    for step in 0..<40 {
        try rig.show(
            "zsh\n" + numbered("printed", (step * 300)..<(step * 300 + 1_000)),
            title: "zsh",
            app: "Terminal",
            newestPart: true,
            at: -5_000 + Double(step) * 100
        )
    }
    let before = try rig.texts()
    try #require(before.count == 40)

    #expect(try rig.deleter.deleteLast(minutes: 15, now: now).records.moments == 3)
    #expect(try rig.texts() == before.dropLast(3))
}

private func showTerminal(_ rig: DeleteRig, _ text: String, at offset: TimeInterval) throws {
    try rig.show(text, title: "zsh", app: "Terminal", newestPart: true, at: offset)
}

@Test(arguments: ["pause", "excluded app"])
func aVeryLongWindowSeenAgainAfterABreakGoesWhole(away: String) throws {
    let rig = try DeleteRig()
    defer { rig.cleanUp() }
    try rig.show("walnut recipe", title: "Recipe", at: -3_000)
    for step in 0..<3 {
        let rows = (step * 3)..<(step * 3 + 1_000)
        try showTerminal(rig, numbered("printed", rows), at: -2_500 + Double(step) * 100)
    }
    if away == "pause" {
        try rig.pause(at: -1_200)
    } else {
        try rig.show("secret", title: "Vault", app: "Vault", at: -1_200)
    }
    try showTerminal(rig, numbered("printed", 9..<1_009), at: -600)
    try #require(try rig.texts().count == 5)

    #expect(try rig.deleter.deleteLast(minutes: 15, now: now).records.moments == 4)
    #expect(try rig.texts() == ["walnut recipe"])
}

@Test func aLineThatNeverLeavesTheScreenTakesOnlyItsOwnPart() throws {
    let rig = try DeleteRig()
    defer { rig.cleanUp() }
    try showTerminal(rig, numbered("printed", 0..<1_000), at: -5_000)
    let prompt = "me@mac recall %"
    try showTerminal(
        rig,
        numbered("printed", 0..<1_000) + "\ncd recall\n" + prompt,
        at: -4_900
    )
    for step in 1...20 {
        let rows = (step * 300)..<(step * 300 + 1_000)
        try showTerminal(
            rig,
            numbered("printed", rows) + "\n" + prompt,
            at: -4_900 + Double(step) * 100
        )
    }
    let before = try rig.texts()
    try #require(before.count == 22)
    try #require(before[1] == "cd recall\n" + prompt)
    for offset in [-4_850.0, -3_850, -2_850] {
        try rig.database.pins.insert(Pin(time: now + offset, app: "Terminal", title: "zsh"))
    }

    let report = try rig.deleter.deleteLast(minutes: 15, now: now)

    #expect(report.records.moments == 4)
    #expect(report.records.pins == 2)
    #expect(try rig.texts() == [before[0]] + before[2..<19])
    #expect(try rig.database.pins.newest().map(\.time) == [now - 3_850])
}

@Test(arguments: [false, true])
func everyDeletedPartOfALongWindowStaysGoneAfterARestore(hasPictures: Bool) async throws {
    let rig = try DeleteRig()
    defer { rig.cleanUp() }
    let prompt = "me@mac recall %"
    let first = numbered("printed", 0..<1_000)
    try showTerminal(rig, first, at: -5_000)
    try showTerminal(rig, first + "\ncd recall\n" + prompt, at: -4_900)
    for offset in [-4_850.0, -3_850, -2_850] {
        try rig.database.pins.insert(Pin(time: now + offset, app: "Terminal", title: "zsh"))
    }
    for step in 1...20 {
        if step == 19, !hasPictures { try await rig.backUp(at: -3_050) }
        let rows = (step * 300)..<(step * 300 + 1_000)
        try showTerminal(
            rig,
            numbered("printed", rows) + "\n" + prompt,
            at: -4_900 + Double(step) * 100
        )
    }
    if hasPictures {
        _ = try rig.database.insertVideo(
            VideoSegment(
                displayID: 1,
                file: "media/video/2027-01-15/\(UUID().uuidString).mp4.enc",
                startedAt: now - 3_100,
                endedAt: now - 3_090,
                bytes: 1,
                width: 2,
                height: 2
            ),
            frames: [PendingFrame(capturedAt: now - 3_095, offsetMilliseconds: 5_000)]
        )
        try await rig.backUp(at: -2_850)
    }
    let before = try rig.texts()
    try #require(before.count == 22)

    let report = try rig.deleter.deleteLast(minutes: 15, now: now)

    #expect(report.records.moments == 4)
    #expect(report.records.pins == 2)
    let kept = [before[0]] + before[2..<19]
    let texts = try rig.texts()
    #expect(texts.filter { !$0.isEmpty } == kept)
    #expect(texts.count == (hasPictures ? 22 : 18))
    let record = try #require(try rig.database.deletionsWaitingForBackup().first?.rows)
    #expect(record.moments.count == (hasPictures ? 0 : 4))
    #expect(record.emptied.count == (hasPictures ? 4 : 0))
    #expect(record.pins.count == 2)
    let (result, new) = try await rig.restored()
    #expect(result.deletionsReplayed == 1)
    #expect(try new.moments.search("item6950").isEmpty)
    #expect(try !new.moments.search("item2950").isEmpty)
    try rig.expectSameHistory(in: new)
}

@Test func anOlderCopyOfAVeryLongWindowIsTimedFromItsFirstPart() throws {
    let rig = try DeleteRig()
    defer { rig.cleanUp() }
    try showTerminal(rig, numbered("printed", 0..<1_000), at: -6_000)
    try rig.pause(at: -5_950)
    rig.pipeline.forgetLastSaved()
    try showTerminal(rig, numbered("printed", 0..<1_000), at: -5_900)
    for step in 1...4 {
        let rows = (step * 3)..<(step * 3 + 1_000)
        try showTerminal(rig, numbered("printed", rows), at: -6_000 + Double(step) * 1_000)
    }
    try #require(try rig.texts().count == 6)

    #expect(try rig.deleter.deleteLast(minutes: 15, now: now).records.moments == 6)
    #expect(try rig.texts().isEmpty)
}

@Test func anEarlierPartOfACopyStays() throws {
    let rig = try DeleteRig()
    defer { rig.cleanUp() }
    for step in 0..<4 {
        try rig.show(
            filled("marker", (step * 80)..<(step * 80 + 160)),
            at: -2_000 + Double(step) * 10
        )
    }
    let before = try rig.texts()
    try #require(before.count == 2)
    try rig.show(try #require(before.last), title: "Diary (Edited)", at: -1_500)

    #expect(try rig.deleter.deleteLast(minutes: 15, now: now).records.moments == 2)
    #expect(try rig.texts() == before.dropLast())
}

@Test func longPagesReadQuicklyInOneWindowStay() throws {
    let rig = try DeleteRig()
    defer { rig.cleanUp() }
    for page in 0..<20 {
        try rig.show(
            filled("page\(page)line", 0..<270),
            title: "book.pdf",
            at: -2_000 + Double(page) * 50
        )
    }
    let before = try rig.texts()

    #expect(try rig.deleter.deleteLast(minutes: 15, now: now).records.moments == 1)
    #expect(try rig.texts() == before.dropLast())
}

@Test func aPageThatNowReadsAsEmptyKeepsTheOneBeforeIt() throws {
    let rig = try DeleteRig()
    defer { rig.cleanUp() }
    try rig.show("walrus diary", at: -1_400)
    try rig.show("", at: -1_200)

    try rig.expectOnlyTheOpenPageGoes()
}

@Test func pinsOfAnotherChatInTheSameWindowStay() throws {
    let rig = try DeleteRig()
    defer { rig.cleanUp() }
    try rig.show("walnut chat", title: "Chat", at: -2_000)
    try rig.show("violet chat", title: "Chat", at: -1_000)
    try rig.database.pins.insert(Pin(time: now - 1_005, app: "Notes", title: "Chat"))
    try rig.database.pins.insert(Pin(time: now - 995, app: "Notes", title: "Chat"))

    #expect(try rig.deleter.deleteLast(minutes: 15, now: now).records.pins == 1)
    #expect(try rig.database.pins.newest().map(\.time) == [now - 1_005])
}

private let longMessage = """
    Hi, I talked to the doctor and they said yes to the visit, so can you call me when you are \
    home and tell me if the money for the rent is there, I do not want to pay it late again, \
    and please ask my sister to sign the papers and send them back to the bank
    """

@Test(arguments: [contacts + "\n", ""])
func shortMessagesMadeOfTheWordsInALongOneStay(sidebar: String) throws {
    let rig = try DeleteRig()
    defer { rig.cleanUp() }
    let messages = [
        "I do not want to call the doctor", "the bank said yes", "my sister is home",
        "not the papers", "sign the visit papers", "call the sister", "pay the bank",
    ]
    for (index, message) in messages.enumerated() {
        try rig.show(
            sidebar + message,
            title: "Chat",
            app: "Chat",
            at: -9_000 + Double(index) * 300
        )
    }
    try rig.show(sidebar + longMessage, title: "Chat", app: "Chat", at: -1_200)

    try rig.expectOnlyTheOpenPageGoes()
}

@Test func anotherMessageBesideALongListStays() throws {
    let rig = try DeleteRig()
    defer { rig.cleanUp() }
    let list = filled("sender", 0..<60)
    for (index, body) in ["the walnut results came back", "invoices are attached", "closed"]
        .enumerated()
    {
        try rig.show(
            list + "\n" + body,
            title: "Mail",
            app: "Mail",
            at: -3_000 + Double(index) * 600
        )
    }

    try rig.expectOnlyTheOpenPageGoes()
}

@Test func aNumberThatOnlyBeginsALongerOneIsNotTheSame() throws {
    let rig = try DeleteRig()
    defer { rig.cleanUp() }
    try rig.show("Balance 12", title: "Bank", at: -2_000)
    try rig.show("Balance 1200", title: "Bank", at: -1_800)

    try rig.expectOnlyTheOpenPageGoes()
}

@Test func aShortPageAfterALongOneIsNotItsPart() throws {
    let rig = try DeleteRig()
    defer { rig.cleanUp() }
    try rig.show(filled("clause", 0..<240), title: "Preview", app: "Preview", at: -1_100)
    try rig.show("holiday photo", title: "Preview", app: "Preview", at: -1_060)

    try rig.expectOnlyTheOpenPageGoes()
}

@Test func aLongPageInTheSameWindowIsNotTakenForAPart() throws {
    let rig = try DeleteRig()
    defer { rig.cleanUp() }
    for edit in 0..<6 {
        try rig.show(
            filled("clause", 0..<(265 + edit)),
            title: "Preview",
            at: -1_700 + Double(edit) * 100
        )
    }
    try rig.show(filled("photo", 0..<40), title: "Preview", at: -1_160)

    try rig.expectOnlyTheOpenPageGoes()
}

@Test func aPinOfAKeptPageStaysAfterTheClockMovedBack() throws {
    let rig = try DeleteRig()
    defer { rig.cleanUp() }
    try rig.show("walnut chat", title: "Chat", at: -1_000)
    try rig.database.pins.insert(Pin(time: now - 995, app: "Notes", title: "Chat"))
    try rig.show("violet garden", title: "Chat", at: -1_800)

    #expect(try rig.deleter.deleteLast(minutes: 15, now: now).records.pins == 0)
    #expect(try rig.texts() == ["walnut chat"])
}

@Test func aReplacedPageFromAFastClockStays() throws {
    let rig = try DeleteRig()
    defer { rig.cleanUp() }
    try rig.show("walnut plan", title: "Plan", at: -600)
    try rig.show("walnut plan and more", title: "Plan", at: -3_590)
    try rig.show("violet garden", title: "Garden", at: -3_000)
    try rig.show("tulip market", title: "Market", at: -2_000)

    #expect(try rig.deleter.deleteLast(minutes: 15, now: now).records.moments == 1)
    #expect(try Set(rig.texts()) == ["violet garden", "walnut plan and more"])
}

@Test func aSecondDeleteAfterACopyFromAFastClockTakesNothingMore() throws {
    let rig = try DeleteRig()
    defer { rig.cleanUp() }
    try rig.show("tulip market", title: "Market", at: -5_000)
    try rig.show("walrus diary", at: -100)
    try rig.show("walrus diary", title: "Diary (Edited)", at: -1_500)

    for _ in 0..<2 {
        try rig.deleter.deleteLast(minutes: 15, now: now)
        #expect(try rig.texts() == ["tulip market"])
    }
}

@Test func sheetsFilledWithTheSameFewValuesStay() throws {
    let rig = try DeleteRig()
    defer { rig.cleanUp() }
    for month in 0..<6 {
        let cells = (0..<400).map { $0 % (month + 4) == 0 ? "A" : $0 % 7 == month ? "L" : "P" }
        try rig.show(
            contacts + "\n" + cells.joined(separator: "\n"),
            title: "Month \(month)",
            app: "Sheets",
            at: -4_000 + Double(month) * 500
        )
    }

    try rig.expectOnlyTheOpenPageGoes()
}

@Test func aCorrectedWordLeavesOnlyCopiesFromBeforeAnotherCorrection() throws {
    let rig = try DeleteRig()
    defer { rig.cleanUp() }
    let lines = (0..<40).map { "day \($0) was spent on the walrus diary" }
    var later = lines
    later[20] = "day 20 was wasted on the walrus diary"
    var latest = later
    latest[30] = "day 30 was wasted on the walrus diary"
    for (index, page) in [lines, later, latest].enumerated() {
        try rig.show(page.joined(separator: "\n"), at: -2_000 + Double(index) * 300)
    }

    #expect(try rig.deleter.deleteLast(minutes: 15, now: now).records.moments == 2)
    #expect(try rig.texts() == [lines.joined(separator: "\n")])
}

@Test func aLineOfOtherReadingsStays() throws {
    let rig = try DeleteRig()
    defer { rig.cleanUp() }
    for day in 1...3 {
        let readings = (0..<30).map { "\(($0 * 37 + day * 53) % 900) ml" }.joined(separator: " ")
        try rig.show(
            filled("shared", 0..<60) + "\n" + readings,
            title: "Day \(day)",
            at: -3_000 + Double(day) * 500
        )
    }

    try rig.expectOnlyTheOpenPageGoes()
}
