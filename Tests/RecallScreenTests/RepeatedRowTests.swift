import RecallCore
import Testing

@testable import RecallScreen

private let limits = TextWalkLimits(
    maxDepth: 50,
    maxNodes: 4000,
    maxCharacters: 100_000,
    maxDuration: .seconds(60)
)

private func saved(_ rows: [String]) -> String {
    let window = FakeNode.group(rows.map(FakeNode.text))
    return Redactor().redact(TextWalker(limits: limits).collectText(from: window))
}

private func block(_ letter: String) -> [String] {
    let line = String(repeating: "MIIEowIBAAKCAQE" + letter, count: 4)
    return ["-----BEGIN RSA PRIVATE KEY-----", line, "-----END RSA PRIVATE KEY-----"]
}

@Test func theSameRowsInOneTextAreMasked() {
    for rows in [
        ["Paid", "4111", "1111", "1111", "1111", "Total"],
        ["Password:", "Correct!Horse#2024", "Password:", "Other!Secret#2025"],
        ["api_key:", "Zx9Qw8Er7Ty6Ui5Op4As3Df2", "api_key:", "Yw8Pv7Dq6Sx5Th4Nn3Zr2Ce1"],
        block("B") + block("C"),
    ] {
        let text = saved([rows.joined(separator: "\n")])
        for part in ["1111", "Horse", "Secret", "Zx9", "Yw8", "MIIE"] {
            #expect(!text.contains(part), "\(rows) became \(text)")
        }
    }
}

@Test func aNumberWithRepeatedGroupsInBoxesIsMasked() {
    for boxes in [
        ["4111", "1111", "1111", "1111"], ["5555", "5555", "5555", "4444"],
        ["4242", "4242", "4242", "4242"],
    ] {
        let text = saved(["Paid"] + boxes + ["Total"])
        #expect(!boxes.contains(where: text.contains), "\(boxes) became \(text)")
    }
}

@Test func aGroupShownEarlierStillCountsInALaterNumber() {
    let text = saved(["Ends in 7447", "7447", "Card", "4111", "5222", "6333", "7447", "Total"])
    #expect(!text.contains("5222") && !text.contains("6333"))
}

@Test func aSecondValueUnderARepeatedLabelIsMasked() {
    let passwords = saved(["Password:", "Correct!Horse#2024", "Password:", "Other!Secret#2025"])
    #expect(!passwords.contains("Horse") && !passwords.contains("Secret"))
    let keys = saved([
        "api_key:", "Zx9Qw8Er7Ty6Ui5Op4As3Df2", "api_key:", "Yw8Pv7Dq6Sx5Th4Nn3Zr2Ce1",
    ])
    #expect(!keys.contains("Zx9") && !keys.contains("Yw8"))
}

@Test func aSecondBlockWithTheSameFirstAndLastLinesIsMasked() {
    #expect(!saved(["Notes"] + block("B") + block("C") + ["Done"]).contains("MIIE"))
}

@Test func ordinaryRepeatedRowsAreStillSavedOnce() {
    #expect(saved(["Reply", "Hello", "Reply", "Bye", "Reply"]) == "Reply\nHello\nBye")
}

private func eachRowOnce(_ rows: [String]) -> String {
    var seen: Set<String> = []
    return Redactor().redact(rows.filter { seen.insert($0).inserted }.joined(separator: "\n"))
}

@Test func ordinaryRepeatedNumbersAreSavedAsBefore() {
    var column: [String] = []
    var table: [String] = []
    for index in 0..<400 {
        let step: Int = (index * 37) % 50
        column.append(String(3_000 + step * 71))
        table.append(contentsOf: [
            "Item \(index)", String(4_500 + index % 7), String(3_100 + index % 3),
        ])
    }
    let windows: [[String]] = [
        column, table,
        ["2024", "2025", "2024", "2026", "2025", "2024"],
        ["45.00", "12.50", "45.00", "45.00", "12.50"],
        ["1,204", "3,500", "1,204", "3,500"],
        ["555", "010", "4477", "555", "010", "4488", "555", "010", "4477"],
        ["555-010-4477", "555-010-4488", "555-010-4477"],
        ["(555) 010-4477", "(555) 010-4477"], ["10:30", "11:00", "10:30"],
        ["Total", "100", "100", "250", "Total", "100"],
        ["From:", "Sam Smith", "From:", "Alexandrina", "From:", "Sam Smith"],
        ["Link:", "https://garden.example/one", "Link:", "https://garden.example/two"],
        ["Order", "45001232", "45001232", "Shipped"], ["30349", "30349", "40404"],
        ["450", "012", "450", "012"], ["Copy", "Download", "Copy", "Settings", "Copy"],
    ]
    for rows in windows {
        #expect(saved(rows) == eachRowOnce(rows), "\(rows.prefix(12))")
    }
}

@Test func onlyTheRowsAMaskNeedsComeBack() {
    let text = saved([
        "Reply", "Paid", "4111", "1111", "1111", "1111", "Reply", "100", "Total", "100",
    ])
    #expect(text == "Reply\nPaid\n[REDACTED:card]\n100\nTotal")
}

@Test func aRepeatedNumberAtTheCharacterLimitLeavesNoPart() {
    var short = limits
    short.maxCharacters = 24
    let rows = ["Paid", "4111", "1111", "1111", "1111", "Total and more words here"]
    let window = FakeNode.group(rows.map(FakeNode.text))
    let text = Redactor().redact(TextWalker(limits: short).collectText(from: window))
    #expect(!text.contains("4111") && !text.contains("1111"))
}

@Test func aPageKeepsTheRowsAMaskNeeds() {
    let address = "https://garden.example/board"
    let rows = ["Paid", "4111", "1111", "1111", "1111", "Total"].map(FakeNode.text)
    let area = FakeNode(role: "AXWebArea", url: address, children: rows)
    let window = FakeNode(role: "AXWindow", children: [area])
    let page = TextWalker(limits: limits).browserText(from: window, address: address)
    #expect(Redactor().redact(page.walk.text) == "Paid\n[REDACTED:card]\nTotal")
}

@Test func aTextInsideALinkWithTheSameTitleIsNotARepeat() {
    let links = ["4504", "4505"].map { number in
        FakeNode(role: "AXLink", title: number, children: [.group([.text(number)])])
    }
    let digits = (4_500...4_599).map(String.init)
    for first in digits {
        for second in digits.prefix(20) where first != second {
            let pair = [first, second].map { number in
                FakeNode(role: "AXLink", title: number, children: [.group([.text(number)])])
            }
            let text = TextWalker(limits: limits).collectText(from: FakeNode.group(pair))
            #expect(text == first + "\n" + second)
        }
    }
    #expect(TextWalker(limits: limits).collectText(from: FakeNode.group(links)) == "4504\n4505")
}

@Test func firstAndLastLinesOfAKeyInOrdinaryTextStaySkipped() {
    let key = block("B")
    let guide = [
        "Your file must start with", key[0], "and end with", key[2], "Copy", "Download", key[2],
        "Then save it",
    ]
    let text = saved(["Notes"] + key + guide)
    for row in ["Your file must start with", "and end with", "Copy", "Download", "Then save it"] {
        #expect(text.contains(row))
    }
    #expect(!text.contains("MIIE"))
}

@Test func aSignInItsOwnRowStillJoinsALabelAndItsValue() {
    let rows = [
        "api_key", "=", "Zx9Qw8Er7Ty6Ui5Op4As3Df2", "auth_token", "=", "Yw8Pv7Dq6Sx5Th4Nn3Zr2Ce1",
        "api_key", "=", "Vt7Kb6Lm5Nc4Xz3Qa2Ws9Ed8",
    ]
    let text = saved(rows)
    #expect(!text.contains("Zx9") && !text.contains("Yw8") && !text.contains("Vt7"))
}

@Test func boxesBesideOtherBoxesAreMasked() {
    let card = ["4111", "1111", "1111", "1111"]
    for rows in [
        card + ["12", "2028", "123"], card + card, ["4111", "-", "1111", "-", "1111", "-", "1111"],
        card + ["5555", "5555", "5555", "4444"],
    ] {
        let text = saved(["Paid"] + rows + ["Total"])
        #expect(
            !text.contains("4111") && !text.contains("1111") && !text.contains("5555"),
            "\(text)"
        )
    }
}

@Test func aRepeatedFirstLineOfAKeyNeverHidesWhatFollowsTheKey() {
    let key = block("B")
    let sample = String(repeating: "QUJDREVGR0hJSktM", count: 4)
    let after = ["Restart the server.", "Contact support"]
    let closed = saved(
        ["Notes"] + key + ["Step 2: paste it like this", key[0], sample, "...", key[2]] + after
    )
    #expect(after.allSatisfy(closed.contains))
    #expect(!closed.contains("QUJD") && !closed.contains("MIIE"))
    let open = saved(
        ["Notes"] + key + ["Step 2: paste it like this", key[0], sample, "..."] + after
    )
    #expect(after.allSatisfy(open.contains))
    let atTheEnd = saved(["Notes"] + key + ["Another one", key[0], sample])
    #expect(!atTheEnd.contains("QUJD"))
}

@Test func aSecondKeyWithHeaderLinesIsMasked() {
    let headers = ["Proc-Type: 4,ENCRYPTED", "DEK-Info: AES-256-CBC,00"]
    let keys = ["B", "C"].flatMap { letter in
        let key = block(letter)
        return [key[0]] + headers + [key[1], key[2]]
    }
    let text = saved(["Notes"] + keys + ["Done"])
    #expect(!text.contains("MIIE"))
    #expect(text.hasSuffix("Done"))
}
