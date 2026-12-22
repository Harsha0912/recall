import Foundation
import RecallCore
import Testing

@testable import RecallScreen

private var limits: TextWalkLimits {
    var limits = TextWalkLimits.standard
    limits.maxDuration = .seconds(60)
    return limits
}

private let place = WindowPlace(
    processID: 1,
    frame: CGRect(x: 0, y: 0, width: 800, height: 600),
    title: "Garden"
)

private func area(_ text: String, showing part: Range<Int>?) -> FakeNode {
    let node = FakeNode(role: "AXTextArea", value: text)
    node.shownRange = part.map { NSRange(location: $0.lowerBound, length: $0.count) }
    return node
}

private func saved(_ nodes: [FakeNode]) -> String {
    TextWalker(limits: limits).collectText(from: FakeNode.group(nodes))
}

private func rows(_ count: Int) -> [String] {
    (0..<count).map { "row \($0) of what the program printed" }
}

@Test func aLongTerminalSavesItsNewestRows() {
    let text = rows(5_000).joined(separator: "\n")
    let end = text.utf16.count
    let kept = saved([.text("zsh"), area(text, showing: (end - 2_000)..<end)])
    #expect(kept.hasPrefix("zsh\nrow "))
    #expect(kept.hasSuffix("row 4999 of what the program printed"))
    #expect(!kept.contains("row 10 of"))
    #expect(kept.count <= 50_000 && kept.count > 49_800)
}

@Test func aLongDocumentSavesWhatIsOnScreenAndTheTextAboveIt() {
    let all = rows(6_000)
    let text = all.joined(separator: "\n")
    let place = (text as NSString).range(of: "row 3000 of").location
    let kept = saved([area(text, showing: place..<(place + 1_500))])
    #expect(kept.contains("row 3000 of") && kept.contains("row 3030 of"))
    #expect(kept.contains("row 2000 of"))
    #expect(!kept.contains("row 100 of") && !kept.contains("row 3100 of"))
    #expect(kept.split(separator: "\n").allSatisfy { all.contains(String($0)) })
}

@Test func theTopOfALongDocumentIsSavedAsBefore() {
    let text = rows(5_000).joined(separator: "\n")
    let before = saved([area(text, showing: nil)])
    #expect(before.hasPrefix("row 0 of"))
    for start in [0, 10_000, 40_000] {
        #expect(saved([area(text, showing: start..<(start + 1_500))]) == before)
    }
}

@Test func aTextThatFitsIsNeverAskedForItsVisiblePart() {
    let node = area(rows(500).joined(separator: "\n"), showing: 0..<100)
    #expect(saved([node]) == rows(500).joined(separator: "\n"))
    #expect(node.shownQuestions == 0)
}

@Test func anAppThatCannotSayWhatIsOnScreenIsReadAsBefore() {
    let text = rows(5_000).joined(separator: "\n")
    let end = text.utf16.count
    for part in [nil, 0..<0, (end + 10)..<(end + 500)] {
        #expect(saved([area(text, showing: part)]).hasPrefix("row 0 of"))
    }
}

@Test func charactersOfAnyWidthKeepTheirPlace() {
    let all = (0..<4_000).map { "\($0) caf\u{65}\u{301} \u{1F468}\u{200D}\u{1F469} note" }
    let text = all.joined(separator: "\r\n")
    let end = text.utf16.count
    let kept = saved([area(text, showing: (end - 900)..<end)])
    #expect(kept.hasSuffix(all[3_999]))
    #expect(kept.split(whereSeparator: \.isNewline).allSatisfy { all.contains(String($0)) })
}

private let line = String(repeating: "MIIEowIBAAKCAQEA", count: 4)
private func keyRows(_ count: Int) -> String {
    Array(repeating: line, count: count).joined(separator: "\n")
}

private let secrets: [(String, [String])] = [
    ("Password:\nCorrect!Horse#2024", ["Correct", "Horse"]),
    ("<password>correct horse battery staple</password>", ["correct", "horse", "staple"]),
    ("api_key:\nZx9Qw8Er7Ty6Ui5Op4As3Df2", ["Zx9"]),
    ("password: \"correct horse battery staple\"", ["correct", "horse"]),
    ("security code is four eight one two", ["four", "eight"]),
    ("Paid\n4111\n5222\n6333\n7447\nTotal", ["5222\n6333", "6333\n7447"]),
    ("4111 5222 6333 7447", ["5222 6333", "6333 7447"]),
    (
        "-----BEGIN RSA PRIVATE KEY-----\n\(keyRows(30))\nAbC9xyz=\n-----END RSA PRIVATE KEY-----",
        ["MIIE", "AbC9"]
    ),
    (
        "Private-Lines: 14\n\(keyRows(14))",
        ["MIIE"]
    ),
    ("sk-abcdefghijklmnop1234567890\nZx9Qw8Er7Ty6", ["Zx9", "sk-a"]),
]

@Test(arguments: secrets.indices)
func aSecretAtEitherEdgeOfTheNewestPartLeavesNoPart(index: Int) {
    let (secret, parts) = secrets[index]
    #expect(parts.allSatisfy { !Redactor().redact(secret).contains($0) })
    var small = limits
    small.maxCharacters = 6_000
    let above = rows(400).joined(separator: "\n") + "\n"
    let below = "\n" + rows(400).joined(separator: "\n")
    let text = above + secret + below
    let top = above.utf16.count
    let step = secret.count > 200 ? 37 : 1
    for offset in stride(from: -3, through: secret.count + 3, by: step) {
        let ends = [top + offset + 6_000, top + offset]
        for end in ends where end <= text.utf16.count {
            let node = area(text, showing: (end - 1_000)..<end)
            let walker = TextWalker(limits: small)
            let kept = Redactor().redact(walker.collectText(from: FakeNode.group([node])))
            #expect(!parts.contains(where: kept.contains), "offset \(offset)")
            #expect(kept.count > 2_000, "offset \(offset)")
        }
    }
}

@Test func aSecretAtTheEdgeOfOneLongRowLeavesNoPart() {
    let filler = String(repeating: "ordinary words ", count: 600)
    var small = limits
    small.maxCharacters = 5_000
    for (secret, parts) in secrets where !secret.contains("\n") {
        let text = filler + secret + " " + filler
        let top = filler.utf16.count
        for offset in 0...secret.count {
            for end in [top + offset + 5_000, top + offset] {
                let node = area(text, showing: (end - 1_000)..<end)
                let walker = TextWalker(limits: small)
                let kept = Redactor().redact(walker.collectText(from: FakeNode.group([node])))
                #expect(!parts.contains(where: kept.contains), "\(secret) \(offset)")
            }
        }
    }
}

private func list(_ all: [String], showing part: Range<Int>) -> FakeNode {
    let nodes = all.map { FakeNode(role: "AXRow", children: [.text($0)]) }
    let table = FakeNode(role: "AXTable", children: nodes)
    table.shownRows = Array(nodes[part])
    return table
}

@Test func aLongChatListSavesWhatIsOnScreen() {
    let all = rows(5_000)
    let kept = saved([.text("Chat"), list(all, showing: 4_960..<5_000), .text("Send")])
    let shown = all[4_960..<5_000].joined(separator: "\n")
    #expect(kept == "Chat\n\(shown)\nSend")
}

@Test func aListWithinTheLimitsIsSavedWhole() {
    let table = list(rows(900), showing: 860..<900)
    #expect(saved([table]) == rows(900).joined(separator: "\n"))
    #expect(table.shownQuestions == 0)
}

@Test func aListThatCannotSayWhatIsOnScreenIsReadAsBefore() {
    let table = list(rows(5_000), showing: 0..<0)
    #expect(saved([table]).hasPrefix("row 0 of"))
}

@Test func secretsAtTheEdgesOfAListLeaveNoPart() {
    let card = ["4111", "5222", "6333", "7447"]
    let key = ["-----BEGIN RSA PRIVATE KEY-----", line, line.lowercased(), "AbC9xyz="]
    let all =
        [
            rows(3_000), ["Password:", "Correct!Horse#2024"], card, key,
            Array(rows(3_010).suffix(10)),
        ]
        .flatMap { $0 }
    for start in 3_000..<3_010 {
        for end in [start + 6, start + 14] where end <= all.count {
            let text = Redactor().redact(saved([list(all, showing: start..<end)]))
            #expect(!text.contains("Horse") && !text.lowercased().contains("miieow"), "\(start)")
            #expect(card.filter(text.contains).count < 2, "\(start) \(end)")
        }
    }
}

private let address = "https://garden.example/thread"

private func page(_ all: [String], showing part: Range<Int>, fields: [FakeNode] = []) -> FakeNode {
    let texts = all.map(FakeNode.text)
    let web = FakeNode(role: "AXWebArea", url: address, children: texts + fields)
    web.pageTexts = Array(texts[part]) + fields
    return FakeNode(role: "AXWindow", children: [web])
}

@Test func aLongPageSavesWhatIsOnScreen() {
    let all = rows(5_000)
    let secret = FakeNode(role: "AXTextField", subrole: "AXSecureTextField", value: "hunter2")
    let draft = FakeNode(role: "AXTextArea", value: "My unsent reply")
    let window = page(all, showing: 2_000..<2_030, fields: [secret, draft])
    let read = TextWalker(limits: limits).browserText(from: window, address: address)
    let shown = all[2_000..<2_030].joined(separator: "\n")
    #expect(read.walk.text == "\(shown)\nMy unsent reply")
    #expect(!secret.valueWasRead)
}

@Test func aPageWithinTheLimitsIsSavedWhole() {
    let window = page(rows(800), showing: 0..<30)
    let read = TextWalker(limits: limits).browserText(from: window, address: address)
    #expect(read.walk.text == rows(800).joined(separator: "\n"))
    #expect(window.allChildren[0].shownQuestions == 0)
}

private func pageText(_ children: [FakeNode], showing shown: [FakeNode]) -> String {
    let filler = rows(4_500).map(FakeNode.text)
    let web = FakeNode(role: "AXWebArea", url: address, children: filler + children)
    web.pageTexts = shown
    let window = FakeNode(role: "AXWindow", children: [web])
    let read = TextWalker(limits: limits).browserText(from: window, address: address)
    return Redactor().redact(read.walk.text)
}

@Test func aFieldOnALongPageStaysNextToItsLabel() {
    for (label, value) in [
        ("API key:", "Zx9Qw8Er7Ty6Ui5Op4As3Df2"), ("Password:", "Correct!Horse#2024"),
    ] {
        let field = FakeNode(role: "AXTextField", value: value)
        let texts = [FakeNode.text(label), .text("Save")]
        let kept = pageText([texts[0], field, texts[1]], showing: texts + [field])
        #expect(!kept.contains(value) && kept.contains("Save"))
    }
}

@Test func textThatScrolledApartIsNotReadAsNeighbours() {
    let header = FakeNode.text("Site")
    let footer = FakeNode.text("Chat with us")
    let cases = [
        (["Password:", "Correct!Horse#2024"], "Correct"),
        (["curl -X POST \\", "https://api.example -u bob:hunter2"], "hunter2"),
        (["4111", "5222", "6333", "7447"], "6333"),
        (
            [
                "-----BEGIN RSA PRIVATE KEY-----", line, line.lowercased(),
                "-----END RSA PRIVATE KEY-----",
            ], "MIIE"
        ),
    ]
    for (secret, part) in cases {
        let parts = secret.map(FakeNode.text)
        let visible = parts.dropFirst().filter { $0.value?.hasPrefix("-----END") != true }
        var shown: [FakeNode] = [header]
        shown += visible
        shown.append(footer)
        let kept = pageText(
            [header, .group(rows(3).map(FakeNode.text) + parts), footer],
            showing: shown
        )
        #expect(!kept.contains(part), "\(secret)")
        #expect(kept.contains("Site") && kept.contains("Chat with us"))

        var nodes: [FakeNode] = [header]
        nodes += rows(5_000).map(FakeNode.text)
        nodes += parts
        nodes.append(footer)
        let table = FakeNode(role: "AXTable", children: nodes)
        table.shownRows = shown.reversed()
        let list = Redactor().redact(saved([table]))
        #expect(!list.contains(part), "\(secret)")
        #expect(list.hasPrefix("Site") && list.hasSuffix("Chat with us"))
    }
}

@Test(arguments: ["", "+", "-", " -"])
func numberedKeyRowsOnALongPageStayOut(sign: String) {
    let end = String(line.dropFirst(18))
    let numbered = (12..<60).flatMap { (number: Int) -> [FakeNode] in
        let row = "\(sign)\(number)MIIEowIBAAKCAQEA\(end)"
        return [.text("\(number)"), .text("+"), .text(row)]
    }
    let begin = FakeNode.text("-----BEGIN RSA PRIVATE KEY-----")
    let above = (0..<30).map { FakeNode.text("row above \($0)") }
    let after = FakeNode.text("Copy this file")
    var nodes: [FakeNode] = [begin]
    nodes += above
    nodes += numbered
    nodes.append(after)
    let kept = pageText(nodes, showing: numbered)
    #expect(!kept.contains("MIIE"))
}

@Test func anIconBetweenALabelAndItsValueDoesNotHideTheLabel() {
    let icon = FakeNode(role: "AXImage")
    let command = FakeNode.text("curl -X POST \\")
    let value = FakeNode.text("https://api.example -u bob:hunter2")
    let next = FakeNode.text("Garden notes")
    let kept = pageText([command, icon, value, next], showing: [value, next])
    #expect(!kept.contains("hunter2") && kept.hasSuffix("Garden notes"))
    let apart = pageText([.group([next, command]), .group([value])], showing: [next, value])
    #expect(!apart.contains("hunter2") && apart.contains("Garden notes"))
}

@Test func anIconBetweenVisibleRowsKeepsTheHiddenTextAbove() {
    let command = FakeNode.text("curl -X POST \\")
    let header = FakeNode.text("-H \"Accept: x\" \\")
    let value = FakeNode.text("https://api.example -u bob:hunter2")
    let nodes = [command, header, FakeNode(role: "AXImage"), value]
    #expect(!pageText(nodes, showing: [header, value]).contains("hunter2"))
}

@Test func aNumberColumnNextToAnIdStays() {
    let id = String(repeating: "0a1b2c3d4e", count: 4)
    let numbers = (0..<500).map { "\($0 + 100)" }
    let broken = FakeNode(role: "AXGroup", childrenFail: true)
    var nodes: [FakeNode] = [.text("Commit"), .text(id)]
    nodes += numbers.map(FakeNode.text)
    nodes.append(broken)
    #expect(saved(nodes).contains(id) && saved(nodes).contains("200"))
}

@Test func hiddenTextIsNeverSaved() {
    let balance = FakeNode.text("Balance for account 1234:")
    let frame = FakeNode(role: "AXWebArea", url: "https://other.example", children: [balance])
    let shown = FakeNode.text("Garden notes")
    for hidden in [frame, balance] {
        #expect(pageText([hidden, shown], showing: [shown]) == "Garden notes")
    }
}

@Test func aPageThatSometimesCannotAnswerDoesNotSaveItsTopInBetween() {
    var time = ContinuousClock.now
    let walker = TextWalker(limits: limits, now: { time })
    let memory = LongWindow()
    memory.look(at: .init(bundleID: "web", title: "Garden", place: place, url: address))
    func read(_ window: FakeNode) -> String {
        time += .seconds(4)
        return walker.browserText(from: window, address: address, memory: memory).walk.text
    }
    let good = page(rows(5_000), showing: 2_000..<2_030)
    let bad = page(rows(5_000), showing: 0..<0)
    let shown = read(good)
    #expect(shown.hasPrefix("row 2000 of"))
    for window in [bad, bad, bad, good, bad, bad, bad, bad, good] {
        #expect(read(window) == shown && memory.tookNewest)
    }
    time += .seconds(30)
    #expect(read(bad).hasPrefix("row 0 of") && !memory.tookNewest)
}

@Test func aTerminalThatOnceCannotAnswerDoesNotSaveItsTop() {
    let text = rows(5_000).joined(separator: "\n")
    let end = text.utf16.count
    let node = area(text, showing: (end - 2_000)..<end)
    let walker = TextWalker(limits: limits)
    let memory = LongWindow()
    memory.look(at: .init(bundleID: "terminal", title: "zsh", place: place, url: nil))
    let window = FakeNode.group([node])
    let shown = walker.walkText(from: window, memory: memory).text
    #expect(shown.hasSuffix("row 4999 of what the program printed"))
    node.shownRange = nil
    #expect(walker.walkText(from: window, memory: memory).text == shown)
    memory.reset()
    #expect(walker.walkText(from: window, memory: memory).text.hasPrefix("row 0 of"))
}

@Test func aWindowWithoutAKnownPlaceNeverRepeatsItsLastPart() {
    let walker = TextWalker(limits: limits)
    let memory = LongWindow()
    memory.look(at: .init(bundleID: "web", title: "Garden", place: nil, url: address))
    let good = page(rows(5_000), showing: 2_000..<2_030)
    let bad = page(rows(5_000), showing: 0..<0)
    _ = walker.browserText(from: good, address: address, memory: memory)
    let read = walker.browserText(from: bad, address: address, memory: memory)
    #expect(read.walk.text.hasPrefix("row 0 of"))
}

@Test func aCommandSeveralHiddenRowsAboveStillCounts() {
    let command = FakeNode.text("curl -X POST \\")
    let header = FakeNode.text("-H \"Accept: x\" \\")
    let value = FakeNode.text("https://api.example -u bob:hunter2")
    let next = FakeNode.text("Garden notes")
    let icon = FakeNode(role: "AXButton")
    let shown = [value, next]
    let icons = (0..<5).map { _ in FakeNode(role: "AXButton") }
    let cases: [[FakeNode]] = [
        [command, header, value, next],
        [.group([command, icon]), value, next],
        [.group([.group([command]), .group([header, icon])]), .group([value]), next],
        [command] + icons + [value, next],
    ]
    for nodes in cases {
        let kept = pageText(nodes, showing: shown)
        #expect(!kept.contains("hunter2") && kept.contains("Garden notes"))
    }
    let table = FakeNode(role: "AXTable", children: rows(5_000).map(FakeNode.text) + cases[0])
    table.shownRows = shown
    #expect(Redactor().redact(saved([table])) == "Garden notes")
}

@Test func hiddenTextThatCannotBeReadCostsTheFirstVisibleRow() {
    let broken = FakeNode(role: "AXStaticText", textFails: true)
    let shown = [FakeNode.text("Water the roses"), .text("Garden notes")]
    #expect(pageText([broken] + shown, showing: shown) == "Garden notes")
}

@Test func aDroppedRowStillMasksTheRowsBelowIt() {
    let broken = FakeNode(role: "AXStaticText", textFails: true)
    let icons = (0..<45).map { _ in FakeNode(role: "AXButton") }
    let far = [FakeNode.text("curl https://api.example \\"), .text("-H \"Accept: x\" \\")]
    let next = FakeNode.text("Garden notes")
    let block = "curl https://api.example \\\n-H \"Accept: x\" \\\n-u bob:hunter2\nend of the block"
    let rows: [[FakeNode]] = [
        [.text(block)],
        [.text("curl -X POST \\"), .text("https://api.example -u bob:hunter2")],
    ]
    for hidden in [[broken], icons] {
        for shown in rows {
            let kept = pageText(hidden + shown + [next], showing: shown + [next])
            #expect(!kept.contains("hunter2") && kept.contains("Garden notes"))
        }
    }
    let value = FakeNode.text("https://api.example -u bob:hunter2")
    for between in [far + icons, [far[0]] + icons] {
        let kept = pageText(between + [value, next], showing: [value, next])
        #expect(!kept.contains("hunter2") && kept.contains("Garden notes"))
    }
}

@Test func aLongEditorOnAPageScrolledToItsTopSavesItsTop() {
    let text = rows(5_000).joined(separator: "\n")
    let end = text.utf16.count
    let node = area(text, showing: (end - 2_000)..<end)
    let web = FakeNode(role: "AXWebArea", url: address, children: [node])
    let window = FakeNode.group([web])
    let walker = TextWalker(limits: limits)
    let memory = LongWindow()
    memory.look(at: .init(bundleID: "editor", title: "Plan", place: place, url: nil))
    let bottom = walker.walkText(from: window, memory: memory).text
    #expect(bottom.hasSuffix("row 4999 of what the program printed"))
    node.shownRange = NSRange(location: 0, length: 2_000)
    #expect(walker.walkText(from: window, memory: memory).text.hasPrefix("row 0 of"))
}

@Test func hiddenTextIsNotReadAfterTheTimeLimit() {
    var time = ContinuousClock.now
    var step = Duration.zero
    let walker = TextWalker(
        limits: .standard,
        now: {
            time += step
            return time
        }
    )
    let all = rows(5_000).map(FakeNode.text)
    let table = FakeNode(role: "AXTable", children: all)
    table.shownRows = Array(all[4_900..<4_940])
    let memory = LongWindow()
    memory.look(at: .init(bundleID: "chat", title: "Chat", place: place, url: nil))
    let window = FakeNode.group([table])
    let shown = walker.walkText(from: window, memory: memory).text
    #expect(shown.hasPrefix("row 4900 of"))
    let reads = window.readsBelow
    step = .milliseconds(100)
    #expect(walker.walkText(from: window, memory: memory).text == shown)
    #expect(window.readsBelow - reads < 30)
}

@Test func aLongTokenCutAtTheLowerEdgeLeavesNoPart() {
    let body = String(repeating: "eyJzdWIiOiJib2IifQ", count: 300)
    let token = "eyJhbGciOiJIUzI1NiJ9.\(body).c2lnbmF0dXJlc2lnbmF0dXJl"
    #expect(!Redactor().redact(token).contains("eyJzdWIi"))
    let above = rows(2_000).joined(separator: "\n")
    let text = "\(above)\ntoken \(token)\nlast row"
    let end = above.utf16.count + 2_000
    let kept = Redactor().redact(saved([area(text, showing: (end - 2_500)..<end)]))
    #expect(!kept.contains("eyJ") && kept.contains("row 1999 of"))
}

@Test func aShortWindowWithAFailedPartKeepsWhatItKeptBefore() {
    let id = String(repeating: "0a1b2c3d4e", count: 4)
    let broken = FakeNode(role: "AXGroup", childrenFail: true)
    let nodes: [FakeNode] = [.text("Commit"), .text(id), .text("12"), .text("word"), broken]
    #expect(saved(nodes) == "Commit\n\(id)\n12\nword")
    let numbers: [FakeNode] = [.text("Commit"), .text(id), .text("12"), .text("13"), broken]
    #expect(saved(numbers) == "Commit\n\(id)\n12\n13")
}

@Test func theLastVisiblePartIsNotRepeatedAfterHalfAMinute() {
    var time = ContinuousClock.now
    let walker = TextWalker(limits: limits, now: { time })
    let memory = LongWindow()
    memory.look(at: .init(bundleID: "web", title: "Garden", place: place, url: address))
    let good = page(rows(5_000), showing: 2_000..<2_030)
    let bad = page(rows(5_000), showing: 0..<0)
    for (seconds, start) in [(12, "row 2000 of"), (31, "row 0 of")] {
        memory.reset()
        _ = walker.browserText(from: good, address: address, memory: memory)
        time += .seconds(seconds)
        let read = walker.browserText(from: bad, address: address, memory: memory)
        #expect(read.walk.text.hasPrefix(start))
    }
}

@Test func aDiscardedLongPageIsNotRepeated() {
    let walker = TextWalker(limits: limits)
    let memory = LongWindow()
    memory.look(at: .init(bundleID: "web", title: "Garden", place: place, url: address))
    let good = page(rows(5_000), showing: 2_000..<2_030)
    let bad = page(rows(5_000), showing: 0..<0)
    _ = walker.browserText(from: good, address: address, memory: memory)
    memory.reset()
    let read = walker.browserText(from: bad, address: address, memory: memory)
    #expect(read.walk.text.hasPrefix("row 0 of"))
}

@Test func anotherSiteOrASecureFieldInsideALongPageStaysOut() {
    let ad = FakeNode.text("Text of another site")
    let frame = FakeNode(role: "AXWebArea", url: "https://other.example", children: [ad])
    let dots = FakeNode.text("hunter2")
    let secret = FakeNode(role: "AXTextField", subrole: "AXSecureTextField", children: [dots])
    let shown = FakeNode.text("Garden notes")
    let kept = pageText([.group([frame, secret, shown])], showing: [ad, dots, shown])
    #expect(kept == "Garden notes")
}

@Test func outputThatArrivesDuringTheReadKeepsTheNewestRows() {
    let text = rows(5_000).joined(separator: "\n")
    let end = text.utf16.count
    #expect(saved([area(text, showing: (end - 2_000)..<(end + 300))]).hasSuffix("printed"))
    #expect(!saved([area(text, showing: (end - 2_000)..<(end + 300))]).hasPrefix("row 0 of"))
}

@Test func anAppThatCallsEverythingVisibleIsReadAsBefore() {
    let text = rows(5_000).joined(separator: "\n")
    #expect(saved([area(text, showing: 0..<text.utf16.count)]).hasPrefix("row 0 of"))
}

@Test func emptyLinesAtTheEndDoNotMakeATextTooLong() {
    let text = String(repeating: "word ", count: 9_990) + "end"
    let node = area(text + String(repeating: "\n", count: 100), showing: 45_000..<49_000)
    #expect(saved([node]) == text)
    #expect(node.shownQuestions == 0)
}

@Test func aWindowThatCannotAnswerIsNotAskedEveryTime() {
    var time = ContinuousClock.now
    let walker = TextWalker(limits: limits, now: { time })
    let memory = LongWindow()
    memory.look(at: .init(bundleID: "chat", title: "Chat", place: place, url: nil))
    let table = list(rows(5_000), showing: 0..<0)
    for seconds in [0, 2, 4, 11] {
        time += .seconds(seconds)
        _ = walker.walkText(from: FakeNode.group([table]), memory: memory)
    }
    #expect(table.shownQuestions == 2)
}

@Test func aListThatBecameShortIsSavedWholeWithinTenSeconds() {
    var time = ContinuousClock.now
    let walker = TextWalker(limits: limits, now: { time })
    let memory = LongWindow()
    memory.look(at: .init(bundleID: "chat", title: "Chat", place: place, url: nil))
    _ = walker.walkText(from: FakeNode.group([list(rows(1_450), showing: 0..<40)]), memory: memory)
    let short = FakeNode.group([list(rows(1_400), showing: 0..<40)])
    time += .seconds(11)
    let text = walker.walkText(from: short, memory: memory).text
    #expect(text == rows(1_400).joined(separator: "\n"))
}

@Test func aKnownLongListIsNotReadWholeEveryTime() {
    let all = rows(5_000)
    let memory = LongWindow()
    memory.look(at: .init(bundleID: "chat", title: "Chat", place: place, url: nil))
    let walker = TextWalker(limits: limits)
    _ = walker.walkText(from: FakeNode.group([list(all, showing: 0..<40)]), memory: memory)
    let next = FakeNode.group([list(all, showing: 100..<140)])
    let text = walker.walkText(from: next, memory: memory).text
    #expect(text == all[100..<140].joined(separator: "\n"))
    #expect(next.readsBelow < 200)

    let short = FakeNode.group([list(rows(300), showing: 0..<40)])
    let whole = walker.walkText(from: short, memory: memory).text
    #expect(whole == rows(300).joined(separator: "\n"))
}

extension FakeNode {
    fileprivate var readsBelow: Int { nodeReads + allChildren.reduce(0) { $0 + $1.readsBelow } }
}
