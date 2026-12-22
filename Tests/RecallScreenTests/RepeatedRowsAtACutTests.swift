import RecallCore
import Testing

@testable import RecallScreen

private let roomy = TextWalkLimits(
    maxDepth: 50,
    maxNodes: 4_000,
    maxCharacters: 100_000,
    maxDuration: .seconds(60)
)

private func masked(_ nodes: [FakeNode], limits: TextWalkLimits = roomy) -> String {
    Redactor().redact(TextWalker(limits: limits).collectText(from: FakeNode.group(nodes)))
}

private func everyCut(of rows: [String], after filler: [String] = []) -> [String] {
    let rows = filler + rows
    var texts = [masked(rows.map(FakeNode.text))]
    var length = 0
    for (index, row) in rows.enumerated() {
        guard index >= filler.count else {
            length += row.count
            continue
        }
        var limits = roomy
        limits.maxNodes = index + 2
        texts.append(masked(rows.map(FakeNode.text), limits: limits))
        for characters in length...(length + row.count) where characters > 0 {
            var limits = roomy
            limits.maxCharacters = characters
            texts.append(masked(rows.map(FakeNode.text), limits: limits))
        }
        length += row.count
        for silent in [
            FakeNode(role: "AXGroup", childrenFail: true),
            FakeNode(role: "AXStaticText", textFails: true),
        ] {
            var nodes = rows.map(FakeNode.text)
            nodes[index] = silent
            texts.append(masked(nodes))
            nodes = rows.map(FakeNode.text)
            nodes.insert(silent, at: index)
            texts.append(masked(nodes))
        }
    }
    return texts
}

private func block(_ letter: String) -> [String] {
    let line = String(repeating: "MIIEowIBAAKCAQE" + letter, count: 4)
    return ["-----BEGIN RSA PRIVATE KEY-----", line, "-----END RSA PRIVATE KEY-----"]
}

@Test func aSecondLabelAtACutNeverUncoversItsValue() {
    let rows = [
        "Site one", "Password:", "Correct!Horse#2024", "Site two", "Password:",
        "Other!Secret#2025", "The end",
    ]
    for text in everyCut(of: rows) {
        #expect(!text.contains("Horse") && !text.contains("Secret"), "\(text)")
        #expect(!text.contains("Correct") && !text.contains("Other"), "\(text)")
    }
}

@Test func aSecondKeyLabelAtACutNeverUncoversItsValue() {
    let rows = [
        "First", "api_key:", "Zx9Qw8Er7Ty6Ui5Op4As3Df2", "Second", "api_key:",
        "Yw8Pv7Dq6Sx5Th4Nn3Zr2Ce1", "The end",
    ]
    for text in everyCut(of: rows) {
        #expect(!text.contains("Zx9") && !text.contains("Yw8"), "\(text)")
    }
}

@Test func aSecondBlockAtACutLeavesNoPart() {
    for text in everyCut(of: ["My notes"] + block("B") + block("C") + ["The end"]) {
        #expect(!text.contains("MIIE"), "\(text)")
    }
}

@Test(arguments: [
    ["4111", "1111", "1111", "1111"], ["5555", "5555", "5555", "4444"],
    ["4242", "4242", "4242", "4242"], ["3782", "822463", "10005"],
])
func repeatedGroupsAtACutLeaveNoLongPart(boxes: [String]) {
    for filler in [[], ["Paid with"], ["Ends in \(boxes[0])", "Paid with"]] {
        for text in everyCut(of: ["Paid"] + boxes + ["The end"], after: filler) {
            let rows = text.split(separator: "\n").map(String.init)
            let shown = rows.dropFirst(filler.count).filter(boxes.contains)
            #expect(shown.joined().count <= 6, "\(text)")
        }
    }
}

@Test func placesThatDidNotAnswerStayRightWhenRowsComeBack() {
    let silent = FakeNode(role: "AXGroup", childrenFail: true)
    let card = ["4111", "1111", "1111", "1111"].map(FakeNode.text)
    let nodes =
        [FakeNode.text("Paid")] + card + [.text("Room 12"), .text("3782"), silent]
        + [.text("822463"), .text("10005"), .text("Room 14"), .text("The end")]
    #expect(masked(nodes) == "Paid\n[REDACTED:card]\nRoom 12\nRoom 14\nThe end")
}

@Test func repeatedOrdinaryRowsAtACutLoseOnlyTheLastRow() {
    let rows = ["Reply", "Hello", "Reply", "2024", "2025", "2024", "Bye", "Reply", "Later"]
    var limits = roomy
    limits.maxNodes = 8
    let text = TextWalker(limits: limits).collectText(from: FakeNode.group(rows.map(FakeNode.text)))
    #expect(text == "Reply\nHello\n2024\n2025")
}

@Test(arguments: [
    ["4147", "2023", "3456", "7896"], ["4147", "-", "2023", "-", "3456", "-", "7896"],
    ["3782", "822463", "10005"],
])
func aNumberWhoseFirstGroupWasShownBeforeLeavesNoLongPart(boxes: [String]) {
    let filler = ["Cards", boxes[0], "1111", "2222", "3333", "Next"]
    let rest = boxes.dropFirst().filter { $0 != "-" }
    for text in everyCut(of: boxes + ["The end"], after: filler) {
        let rows = text.split(separator: "\n").map(String.init)
        #expect(rows.filter(rest.contains).joined().count <= 6, "\(text)")
        #expect(text.hasPrefix("Cards"), "\(text)")
    }
}

@Test func aShortLastKeyLineAfterASilentPartIsMasked() {
    let silent = FakeNode(role: "AXStaticText", textFails: true)
    let key = block("B")
    let nodes =
        (["My notes"] + key + [key[0]]).map(FakeNode.text)
        + [silent, .text("rbNRHDaW"), .text(key[2]), .text("The end")]
    let text = masked(nodes)
    #expect(!text.contains("rbNRHDaW") && !text.contains("MIIE"))
    #expect(text.hasSuffix("The end"))
}

@Test func aRowBelowDroppedNumbersStays() {
    let silent = FakeNode(role: "AXGroup", childrenFail: true)
    let nodes =
        ["Reply", "5976", "4147", "4148", "3782", "366671"].map(FakeNode.text)
        + [silent, .text("Exp"), .text("Later")]
    #expect(masked(nodes).hasSuffix("Exp\nLater"))
}

@Test func aSignInItsOwnRowAfterASilentLabelTakesItsValueAlong() {
    let silent = FakeNode(role: "AXStaticText", textFails: true)
    let nodes = [FakeNode.text("Settings"), silent, .text("="), .text("Zx9Qw8Er7Ty6Ui5Op4As3Df2")]
    #expect(!masked(nodes + [.text("The end")]).contains("Zx9"))
}

@Test func shortNumbersBesideASilentPartBringNoCardBack() {
    let card = ["4147", "1111", "2222", "3333"]
    let silent = FakeNode(role: "AXGroup", childrenFail: true)
    let before = (["Cards"] + card + ["Edit"]).map(FakeNode.text)
    let after = (["12", "28"] + card + ["12", "28", "123", "Pay"]).map(FakeNode.text)
    let windows = [
        before + [silent] + after,
        before + (["2222", "3333", "12", "28"]).map(FakeNode.text) + [silent, .text("Pay")],
        before + (card + ["12"]).map(FakeNode.text) + [silent] + after,
    ]
    for nodes in windows {
        let text = masked(nodes)
        let rows = text.split(separator: "\n").map(String.init)
        let whole = SecretChecks.isCardNumber(card.joined())
        let shown = rows.dropFirst(whole ? 0 : 5).filter(card.contains)
        #expect(shown.joined().count <= 6, "\(text)")
        #expect(text.hasSuffix("Pay"), "\(text)")
    }
}

@Test func manySignsAfterASilentPartAreRead() {
    let silent = FakeNode(role: "AXStaticText", textFails: true)
    let signs = Array(repeating: "=", count: 20_000).joined(separator: "\n")
    let nodes = [FakeNode.text("Settings"), silent, .text(signs), .text("The end")]
    #expect(masked(nodes).hasSuffix("The end"))
}
