import Foundation
import RecallCore
import Testing

@testable import RecallScreen

enum WalkStop: CaseIterable {
    case elements
    case time
}

private let roomy = TextWalkLimits(
    maxDepth: 50,
    maxNodes: 1000,
    maxCharacters: 100_000,
    maxDuration: .seconds(60)
)

private final class SteppingClock {
    private var current = ContinuousClock.now

    func tick() -> ContinuousClock.Instant {
        current += .milliseconds(10)
        return current
    }
}

private func masked(_ nodes: [FakeNode], limits: TextWalkLimits = roomy) -> String {
    Redactor().redact(TextWalker(limits: limits).collectText(from: FakeNode.group(nodes)))
}

private func masked(_ nodes: [FakeNode], reading count: Int, stop: WalkStop) -> String {
    var limits = roomy
    switch stop {
    case .elements:
        limits.maxNodes = 1 + count
        return masked(nodes, limits: limits)
    case .time:
        limits.maxDuration = .milliseconds(10 * (1 + count) + 5)
        let walker = TextWalker(limits: limits, now: SteppingClock().tick)
        return Redactor().redact(walker.collectText(from: FakeNode.group(nodes)))
    }
}

private let boxes = ["4111", "5222", "6333", "7447"]
private func showsABox(_ text: String) -> Bool {
    boxes.filter(text.contains).count > 1
}

private let bodyLine = String(repeating: "MIIEowIBAAKCAQEA", count: 4)
private let element = "<password>correct horse battery staple</password>"

@Test func wholeExamplesAreMasked() {
    #expect(!masked([.text(element)]).contains("horse"))
    #expect(!showsABox(masked([.text("Paid")] + boxes.map(FakeNode.text))))
    let tail = [bodyLine, "AbC9xyz=", "-----END RSA PRIVATE KEY-----"]
    #expect(!masked(tail.map(FakeNode.text)).contains("AbC9"))
    #expect(!masked([.text(tail.joined(separator: "\n"))]).contains("MIIE"))
}

@Test(arguments: ["Settings\n", "", String(repeating: "word ", count: 600)])
func aCharacterCutInsideAnElementLeavesNoLongPart(before: String) {
    for kept in 22...48 {
        var limits = roomy
        limits.maxCharacters = before.count + kept
        let text = masked([FakeNode(role: "AXTextArea", value: before + element)], limits: limits)
        #expect(!text.contains("correct"), "kept \(kept)")
    }
}

@Test func aCharacterCutInsideSpelledDigitsLeavesNoLongPart() {
    let line = "security code is four eight one two"
    for kept in 22...34 {
        var limits = roomy
        limits.maxCharacters = 9 + kept
        let text = masked([.text("Settings\n" + line)], limits: limits)
        #expect(!text.contains("four"), "kept \(kept)")
    }
}

@Test(arguments: WalkStop.allCases, 3...4)
func digitsInBoxesLeaveNoLongPart(stop: WalkStop, read: Int) {
    let nodes = [FakeNode.text("Paid"), .text("with")] + boxes.map(FakeNode.text)
    #expect(!showsABox(masked(nodes, reading: 2 + read, stop: stop)))
}

@Test(arguments: WalkStop.allCases, 1...3)
func blockLinesWithoutTheirEndLeaveNoLongPart(stop: WalkStop, read: Int) {
    let nodes = ["Notes", "Friday", bodyLine, bodyLine.lowercased(), "AbC9xyz="]
        .map(FakeNode.text)
    let text = masked(
        nodes + [.text("-----END RSA PRIVATE KEY-----")],
        reading: 2 + read,
        stop: stop
    )
    #expect(!text.lowercased().contains("miieow"))
    #expect(!text.contains("AbC9"))
}

@Test(arguments: WalkStop.allCases)
func aShortLastBlockLineLeavesNoLongPart(stop: WalkStop) {
    let nodes = ["Notes", "Friday", "AbC9xyz=", "-----END RSA PRIVATE KEY-----"].map(FakeNode.text)
    #expect(!masked(nodes, reading: 3, stop: stop).contains("AbC9"))
}

@Test(arguments: 1...3)
func digitsAroundAPartThatIsTooDeepLeaveNoLongPart(before: Int) {
    var limits = roomy
    limits.maxDepth = 1
    var nodes = [FakeNode.text("Paid")] + boxes.map(FakeNode.text) + [.text("Total")]
    nodes[1 + before] = .group([nodes[1 + before]])
    #expect(!showsABox(masked(nodes, limits: limits)))
}

@Test(arguments: 1...3)
func digitsAroundAPartThatDoesNotAnswerLeaveNoLongPart(before: Int) {
    for silent in [
        FakeNode(role: "AXGroup", childrenFail: true),
        FakeNode(role: nil, subrole: "AXSecureTextField"),
        FakeNode(role: "AXStaticText", textFails: true),
        FakeNode(role: "AXLink", textFails: true),
        FakeNode(role: "AXImage", textFails: true),
    ] {
        var nodes = [FakeNode.text("Paid")] + boxes.map(FakeNode.text) + [.text("Total")]
        nodes[1 + before] = silent
        #expect(!showsABox(masked(nodes)))
    }
}

@Test func aPageLeavesNoPartWhereItsReadEnds() {
    let address = "https://garden.example/board"
    func page(_ body: [FakeNode], limits: TextWalkLimits) -> String {
        let area = FakeNode(role: "AXWebArea", url: address, children: body)
        let window = FakeNode(role: "AXWindow", children: [area])
        let read = TextWalker(limits: limits).browserText(from: window, address: address)
        return Redactor().redact(read.walk.text)
    }
    let nodes = [FakeNode.text("Paid"), .text("with")] + boxes.map(FakeNode.text)
    #expect(!showsABox(page(nodes, limits: roomy)))
    var limits = roomy
    limits.maxNodes = 7
    #expect(!showsABox(page(nodes, limits: limits)))
    limits = roomy
    limits.maxCharacters = 9 + 34
    let text = page([.text("Settings\n" + element)], limits: limits)
    #expect(!text.contains("correct"))
    var silent = nodes
    silent[4] = FakeNode(role: "AXGroup", childrenFail: true)
    #expect(!showsABox(page(silent, limits: roomy)))
}

@Test func aReadThatFinishesKeepsEverything() {
    let lines = ["Total", "4111", "5222", "6333", "2026-12-22", bodyLine, "- ", "last"]
    let text = TextWalker(limits: roomy).collectText(from: FakeNode.group(lines.map(FakeNode.text)))
    #expect(
        text
            == ["Total", "4111", "5222", "6333", "2026-12-22", bodyLine, "-", "last"]
            .joined(separator: "\n")
    )
}

@Test func ordinaryTextAroundAPartThatDoesNotAnswerStays() {
    let silent = FakeNode(role: "AXGroup", childrenFail: true)
    let nodes = [
        FakeNode.text("Room 12"), .text("Friday 3"), silent, .text("45 seats"), .text("End"),
    ]
    let text = TextWalker(limits: roomy).collectText(from: FakeNode.group(nodes))
    #expect(text == "Room 12\nFriday 3\n45 seats\nEnd")
}

@Test func aNumberBesideAPasswordFieldStays() {
    let secret = FakeNode(role: "AXTextField", subrole: "AXSecureTextField", value: "correct horse")
    let nodes = [FakeNode.text("555-010-4477"), secret, .text("Sign in")]
    let text = TextWalker(limits: roomy).collectText(from: FakeNode.group(nodes))
    #expect(text == "555-010-4477\nSign in")
}

@Test func onlyTheLastRowsAreLostAtTheCharacterLimit() {
    let rows = (0..<2_000).map { "row \($0) of an ordinary log" }
    var limits = roomy
    limits.maxCharacters = 50_000
    let node = FakeNode(role: "AXTextArea", value: rows.joined(separator: "\n"))
    let text = TextWalker(limits: limits).collectText(from: FakeNode.group([node]))
    #expect(rows.joined(separator: "\n").hasPrefix(text))
    #expect(text.count > 49_900)
}

@Test func aSingleLongRowKeepsAlmostEverything() {
    let row = String(repeating: "ordinary words in one long row ", count: 200)
    var limits = roomy
    limits.maxCharacters = 5_000
    let text = TextWalker(limits: limits).collectText(from: FakeNode.group([.text(row)]))
    #expect(row.hasPrefix(text))
    #expect(text.count > 4_950)
}

@Test func rowsAboveACutKeepTheirMasks() {
    let rows = [
        "Password:\nCorrect!Horse#2024", "PIN: four 8 1", "curl -u harriet:12345678",
        "curl -u harriet:45678901", "https://garden.example/?code=abc:12345678",
    ]
    for row in rows {
        let whole = Redactor().redact(row)
        #expect(whole != row)
        for stop in WalkStop.allCases {
            let nodes = [FakeNode.text("Notes"), .text(row), .text("last"), .text("next")]
            let text = masked(nodes, reading: 3, stop: stop)
            #expect(["Notes", "Notes\n" + whole].contains(text), "\(row) became \(text)")
        }
    }
}

@Test func aColumnOfNumbersLosesOnlyAFewRowsAtItsEnd() {
    let numbers = (0..<900).map { String(3_000 + $0 * 7) }
    let text = TextWalker(limits: roomy).collectText(
        from: FakeNode.group(numbers.map(FakeNode.text))
    )
    #expect(text == numbers.joined(separator: "\n"))
    var limits = roomy
    limits.maxNodes = 801
    let cut = TextWalker(limits: limits).collectText(
        from: FakeNode.group(numbers.map(FakeNode.text))
    )
    #expect(numbers.joined(separator: "\n").hasPrefix(cut))
    #expect(cut.split(separator: "\n").count > 780)
}

@Test func digitsSplitBySeveralGapsLeaveNoLongPart() {
    let silent = FakeNode(role: "AXGroup", childrenFail: true)
    let nodes = [
        FakeNode.text("Paid"), .text("3782"), silent, .text("822463"), silent, .text("10005"),
        .text("Total"),
    ]
    #expect(masked(nodes) == "Paid\nTotal")
}

@Test func aValueWhoseLabelDidNotAnswerIsLeftOut() {
    let silent = FakeNode(role: "AXStaticText", textFails: true)
    for value in ["Correct!Horse#2024", "Zx8Qp2Lm9Vt4Rb7Kc3Wn", bodyLine] {
        #expect(
            masked([.text("Notes"), silent, .text(value), .text("The end")]) == "Notes\nThe end"
        )
    }
    #expect(
        masked([.text("Notes"), silent, .text("Friday"), .text("End")]) == "Notes\nFriday\nEnd"
    )
}

@Test func numbersInAndAroundCompleteCardsAreNotUncovered() {
    let card = ["4111", "5222", "6333", "7447"]
    for extra in [["1200"], ["4500", "3100"], ["98765", "4321"], ["5100 4111"]] {
        for shift in 0...2 {
            let filler = Array(["Notes", "Friday", "Total"].prefix(shift))
            let nodes = (filler + card + extra).map(FakeNode.text) + [.text("last"), .text("next")]
            for read in 1...(nodes.count - 1) {
                #expect(!showsABox(masked(nodes, reading: read, stop: .elements)))
            }
        }
    }
    let nodes = ["Notes", "4111 5222 6333", "7447 1234 5678", "last", "next"].map(FakeNode.text)
    for read in 1...4 { #expect(!showsABox(masked(nodes, reading: read, stop: .elements))) }
}

@Test func whatARowHidesGoesWithIt() {
    let silent = FakeNode(role: "AXStaticText", textFails: true)
    let examples = [
        ["sk-abcdefghijklmnop1234567890", "Zx9Qw8Er7Ty6"],
        ["Database2Password:", "Correct!Horse#2024"],
        ["STRIPE_SECRET_KEY_2024:", "Zx9Qw8Er7Ty6Ui5Op4As3Df2"],
        ["Zx9Qw8Er7Ty6Ui5Op4As3Df2 copied", "ordinary words"],
        ["-u harriet:12345678", "ordinary words"],
    ]
    for rows in examples {
        let nodes = [FakeNode.text("Site"), silent] + rows.map(FakeNode.text)
        let text = masked(nodes + [.text("The end")])
        #expect(!text.contains("Zx9") && !text.contains("Horse") && !text.contains("1234"))
        #expect(text.hasPrefix("Site") && text.hasSuffix("The end"))
    }
    let split = ["Order-A7K9-4111", "5222", "6333", "7447"]
    let text = masked([.text("Site"), silent] + split.map(FakeNode.text) + [.text("The end")])
    #expect(!showsABox(text))
}

@Test func wordsBesideAHashStay() {
    let silent = FakeNode(role: "AXGroup", childrenFail: true)
    let names = (0..<300).map { (index: Int) -> String in
        let letters = (0..<4).map { (place: Int) -> Character in
            let code: Int = 97 + (index >> (place * 2)) % 26
            return Character(UnicodeScalar(UInt8(code)))
        }
        return String(letters) + "\(index)"
    }
    let hash = "a94a8fe5ccb19ba61c4c0873d391e987982fbbd3"
    let words = names.map(FakeNode.text)
    let around = [
        words + [.text(hash), silent, .text("The end")], [silent, .text(hash)] + words,
        [.text(hash)] + words + [silent], [silent] + words + [.text(hash), .text("The end")],
    ]
    for nodes in around {
        let text = TextWalker(limits: roomy).collectText(from: FakeNode.group(nodes))
        #expect(text.split(separator: "\n").count >= 299)
    }
}

@Test func aSilentCellCostsATableOnlyAFewRows() {
    let silent = FakeNode(role: "AXGroup", childrenFail: true)
    var nodes = (0..<900).map { FakeNode.text(String(3_000 + $0 * 7)) }
    nodes.insert(silent, at: 450)
    let text = TextWalker(limits: roomy).collectText(from: FakeNode.group(nodes))
    #expect(text.split(separator: "\n").count > 870)
}

@Test func manySilentPartsAreClosedInReasonableTime() {
    let silent = FakeNode(role: "AXGroup", childrenFail: true)
    let nodes = (0..<450).flatMap {
        [FakeNode.text("row \($0)"), silent, .text("4111\($0 + 1000)")]
    }
    let clock = ContinuousClock()
    let time = clock.measure {
        _ = TextWalker(limits: roomy).collectText(from: FakeNode.group(nodes))
    }
    #expect(time < .seconds(10))
}

@Test func aBlockWithAShorterLastLineBesideASilentPartGoesWhole() {
    let silent = FakeNode(role: "AXGroup", childrenFail: true)
    let last = "Zx9Qw8Er7Ty6Ui5Op4As3Df2"
    for tail in [last, "AbC9xyz="] {
        let rows = [bodyLine, bodyLine.lowercased(), tail].map(FakeNode.text)
        #expect(
            masked([.text("My notes")] + rows + [silent, .text("The end")]) == "My notes\nThe end"
        )
        #expect(
            masked([.text("My notes"), silent] + rows + [.text("The end")]) == "My notes\nThe end"
        )
    }
}

@Test func firstAndLastLinesOfABlockKeepTheirMeaningBesideASilentPart() {
    let silent = FakeNode(role: "AXGroup", childrenFail: true)
    let first = "-----BEGIN RSA PRIVATE KEY-----"
    let last = "-----END RSA PRIVATE KEY-----"
    let body = (0..<25).map { String(format: "%03d", $0) + bodyLine.dropFirst(3) }
    func read(_ rows: [String], then after: [String]) -> String {
        masked(rows.map(FakeNode.text) + [silent] + after.map(FakeNode.text))
    }
    #expect(!read(["Site"], then: [first] + body).contains("AKCAQEA"))
    #expect(!read(["Site"], then: [([first] + body).joined(separator: "\n")]).contains("AKCAQEA"))

    let wrapped = body.flatMap { [String($0.prefix(40)), String($0.dropFirst(40))] }
    #expect(!read(["My site"] + wrapped, then: [last]).contains("AKCAQEA"))
    #expect(!read(["My site", "AbC9xyz="], then: [last]).contains("AbC9"))
    #expect(!read(["My site", "> AbC9xyz="], then: ["> " + last]).contains("AbC9"))

    let ordinary = (0..<100).map { "ordinary row \($0) of the page" }
    let closed = read([first] + body, then: [last] + ordinary)
    #expect(!closed.contains("AKCAQEA"))
    #expect(ordinary.allSatisfy(closed.contains))
    let split = masked(
        ([first] + body.prefix(12)).map(FakeNode.text) + [silent]
            + (body.dropFirst(12) + [last] + ordinary).map(FakeNode.text)
    )
    #expect(!split.contains("AKCAQEA"))
    #expect(ordinary.allSatisfy(split.contains))
}

@Test(arguments: [
    "4111 5222 6333 7447", "4111-5222-6333-7447", "4111522263337447",
    "password: \"correct horse battery staple\"", "PIN is 4 8 1 5 1 6",
    "curl -u harriet:'correct horse battery' https://garden.example",
    "<password>correct horse battery staple</password>",
])
func aCutInsideOneLongParagraphLeavesNoLongPart(secret: String) {
    let before = String(repeating: "ordinary words ", count: 200)
    let after = String(repeating: " more ordinary words", count: 200)
    let whole = Redactor().redact(before + secret + after)
    #expect(whole != before + secret + after)
    for kept in 0...(secret.count + 2) {
        var limits = roomy
        limits.maxCharacters = before.count + kept
        let text = masked([.text(before + secret + after)], limits: limits)
        #expect(whole.hasPrefix(text), "kept \(kept)")
        #expect(text.count > 2_500, "kept \(kept)")
    }
}

@Test func aLongParagraphWithNoSafePlaceToCutIsLeftOut() {
    let row = String(repeating: element, count: 100)
    for kept in 2_500...2_550 {
        var limits = roomy
        limits.maxCharacters = 6 + kept
        #expect(masked([.text("Notes\n" + row)], limits: limits) == "Notes")
        limits.maxCharacters = 5 + kept
        #expect(masked([.text("Notes"), .text(row)], limits: limits) == "Notes")
    }
}

@Test(arguments: ["\n", "\r\n", " \n ", "  "])
func aCutBesideABreakInsideDigitsLeavesNoLongPart(between: String) {
    let before = String(repeating: "ordinary words ", count: 200) + "4111 5222"
    let after = "6333 7447" + String(repeating: " more ordinary words", count: 200)
    let whole = Redactor().redact(before + between + after)
    #expect(!whole.contains("5222") && !whole.contains("6333"))
    for kept in -10...12 {
        var limits = roomy
        limits.maxCharacters = before.count + kept
        let text = masked([.text(before + between + after)], limits: limits)
        #expect(!showsABox(text), "kept \(kept)")
        #expect(text.count > 2_500, "kept \(kept)")
    }
}
