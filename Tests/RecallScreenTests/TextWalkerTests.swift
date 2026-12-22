import Testing

@testable import RecallScreen

private let roomyLimits = TextWalkLimits(
    maxDepth: 50,
    maxNodes: 1000,
    maxCharacters: 10_000,
    maxDuration: .seconds(60)
)

@Test func collectsTextInReadingOrder() {
    let window = FakeNode.group([
        FakeNode(role: "AXHeading", title: "Inbox"),
        .text("Lunch on Friday?"),
        FakeNode(role: "AXTextArea", value: "Sounds good"),
        FakeNode(role: "AXImage", label: "Profile photo"),
    ])
    let text = TextWalker(limits: roomyLimits).collectText(from: window)
    #expect(text == "Inbox\nLunch on Friday?\nSounds good\nProfile photo")
}

@Test func skipsSecureTextFieldsWithoutReadingThem() {
    let passwordByRole = FakeNode(role: "AXSecureTextField", value: "hunter2")
    let passwordBySubrole = FakeNode(
        role: "AXTextField",
        subrole: "AXSecureTextField",
        value: "correct horse"
    )
    let window = FakeNode.group([.text("Sign in"), passwordByRole, passwordBySubrole])

    let text = TextWalker(limits: roomyLimits).collectText(from: window)

    #expect(text == "Sign in")
    #expect(!passwordByRole.valueWasRead)
    #expect(!passwordBySubrole.valueWasRead)
}

@Test func skipsEverythingInsideASecureField() {
    let secure = FakeNode(role: "AXSecureTextField", children: [.text("hidden")])
    let text = TextWalker(limits: roomyLimits).collectText(from: FakeNode.group([secure]))
    #expect(text.isEmpty)
}

@Test func dropsRepeatedAndBlankStrings() {
    let window = FakeNode.group([
        .text("Reply"),
        .text("  Reply  "),
        .text("   "),
        FakeNode(role: "AXLink", title: "Reply"),
        .text("Forward"),
    ])
    let text = TextWalker(limits: roomyLimits).collectText(from: window)
    #expect(text == "Reply\nForward")
}

@Test func ignoresButtonsAndOtherChrome() {
    let window = FakeNode.group([
        FakeNode(role: "AXButton", title: "Close"),
        .text("Body text"),
    ])
    #expect(TextWalker(limits: roomyLimits).collectText(from: window) == "Body text")
}

@Test func stopsAtMaxDepth() {
    var limits = roomyLimits
    limits.maxDepth = 2
    let window = FakeNode.group([
        .text("level 1"),
        .group([.text("level 2"), .group([.text("level 3")])]),
    ])
    #expect(TextWalker(limits: limits).collectText(from: window) == "level 1\nlevel 2")
}

@Test func stopsAtMaxNodes() {
    var limits = roomyLimits
    limits.maxNodes = 3
    let window = FakeNode.group((1...10).map { .text("line \($0)") })
    #expect(TextWalker(limits: limits).collectText(from: window) == "line 1\nline 2")
}

@Test func stopsAtMaxCharactersAndDropsAPartialWord() {
    var limits = roomyLimits
    limits.maxCharacters = 8
    let window = FakeNode.group([.text("abcde"), .text("fghij"), .text("klmno")])
    #expect(TextWalker(limits: limits).collectText(from: window) == "abcde")
}

@Test func cutsTheLastLineAtAWordBoundary() {
    var limits = roomyLimits
    limits.maxCharacters = 22
    let window = FakeNode.group([.text("Card 4111 1111 1111 1111")])
    #expect(TextWalker(limits: limits).collectText(from: window) == "Card")
}

@Test func dropsACardSplitAcrossLinesAtTheCap() {
    var limits = roomyLimits
    limits.maxCharacters = 18
    let window = FakeNode.group([
        .text("Card"), .text("4111"), .text("1112"), .text("1113"), .text("1114"),
    ])
    #expect(TextWalker(limits: limits).collectText(from: window) == "Card")
}

@Test func keepsAPrivateKeyEndMarkerAtTheCap() {
    var limits = roomyLimits
    limits.maxCharacters = 36
    let window = FakeNode.group([.text("AbC9xyz"), .text("-----END RSA PRIVATE KEY-----")])
    let text = TextWalker(limits: limits).collectText(from: window)
    #expect(text == "AbC9xyz\n-----END RSA PRIVATE KEY-----")
}

private let keyLine = String(repeating: "MIIEowIBAAKCAQEA", count: 4)

@Test func dropsAKeyWhoseEndLineTheCapCutShort() {
    var limits = roomyLimits
    limits.maxCharacters = 8 + 64 + 8 + 24
    let window = FakeNode.group([
        .text("Key file"), .text(keyLine), .text("AbC9xyz="),
        .text("-----END RSA PRIVATE KEY-----"),
    ])
    #expect(TextWalker(limits: limits).collectText(from: window) == "Key file")
}

@Test func dropsAKeyInATextAreaWhoseEndLineTheCapCutShort() {
    var limits = roomyLimits
    limits.maxCharacters = 8 + 64 + 1 + 8 + 1 + 24
    let key = "\(keyLine)\nAbC9xyz=\n-----END RSA PRIVATE KEY-----"
    let window = FakeNode.group([.text("Key file"), FakeNode(role: "AXTextArea", value: key)])
    #expect(TextWalker(limits: limits).collectText(from: window) == "Key file")
}

@Test func dropsAKeyBodyWhenTheCapLeavesOutTheEndLine() {
    var limits = roomyLimits
    limits.maxCharacters = 8 + 64 + 64
    let window = FakeNode.group([
        .text("Key file"), .text(keyLine), .text(keyLine.lowercased()),
        .text("-----END RSA PRIVATE KEY-----"),
    ])
    #expect(TextWalker(limits: limits).collectText(from: window) == "Key file")
}

@Test func keepsShortWordLinesAtTheCap() {
    var limits = roomyLimits
    limits.maxCharacters = 12
    let window = FakeNode.group([.text("Inbox"), .text("Archive"), .text("Sent")])
    #expect(TextWalker(limits: limits).collectText(from: window) == "Inbox\nArchive")
}

@Test func keepsShortWordLinesAboveAHashAtTheCap() {
    var limits = roomyLimits
    limits.maxCharacters = 5 + 7 + 40
    let hash = "a94a8fe5ccb19ba61c4c0873d391e987982fbbd3"
    let window = FakeNode.group([.text("Inbox"), .text("Archive"), .text(hash), .text("Sent")])
    #expect(TextWalker(limits: limits).collectText(from: window) == "Inbox\nArchive")
}

@Test func dropsAKeysShortLastLineAboveACutEndLine() {
    var limits = roomyLimits
    limits.maxCharacters = 8 + 8 + 24
    let window = FakeNode.group([
        .text("Key file"), .text("AbC9xyz="), .text("-----END RSA PRIVATE KEY-----"),
    ])
    #expect(TextWalker(limits: limits).collectText(from: window) == "Key file")
}

@Test func dropsAnIndentedKeyWhoseEndLineTheCapCutShort() {
    var limits = roomyLimits
    let yaml = [
        "tls:", "  key: |", "    \(keyLine)", "    AbC9xyz=",
        "    -----END RSA PRIVATE KEY-----",
    ].joined(separator: "\n")
    limits.maxCharacters = yaml.count - 5
    let window = FakeNode.group([FakeNode(role: "AXTextArea", value: yaml)])
    #expect(TextWalker(limits: limits).collectText(from: window) == "tls:\n  key: |")
}

@Test func dropsAQuotedKeyWhoseEndLineTheCapCutShort() {
    var limits = roomyLimits
    let reply = ["> \(keyLine)", "> AbC9xyz=", "> -----END RSA PRIVATE KEY-----"]
        .joined(separator: "\n")
    limits.maxCharacters = 10 + reply.count - 5
    let window = FakeNode.group([
        .text("Bob wrote:"), FakeNode(role: "AXTextArea", value: reply),
    ])
    #expect(TextWalker(limits: limits).collectText(from: window) == "Bob wrote:")
}

@Test func dropsAQuotedKeyWhenTheCapLandsRightAfterTheQuoteMarker() {
    var limits = roomyLimits
    let reply = ["> \(keyLine)", "> AbC9xyz=", "> -----END RSA PRIVATE KEY-----"]
        .joined(separator: "\n")
    limits.maxCharacters = 10 + 80
    let window = FakeNode.group([
        .text("Bob wrote:"), FakeNode(role: "AXTextArea", value: reply),
    ])
    #expect(TextWalker(limits: limits).collectText(from: window) == "Bob wrote:")
}

@Test(arguments: ["- ", "* ", "+ ", "1. ", "12. "])
func dropsAListMarkedKeyBodyWhenTheCapLeavesOutTheEndLine(marker: String) {
    var limits = roomyLimits
    limits.maxCharacters = 5 + marker.count + 64 + marker.count + 64
    let window = FakeNode.group([
        .text("Keys:"), .text("\(marker)\(keyLine)"), .text("\(marker)\(keyLine.lowercased())"),
        .text("\(marker)-----END RSA PRIVATE KEY-----"),
    ])
    #expect(TextWalker(limits: limits).collectText(from: window) == "Keys:")
}

@Test(arguments: ["- ", "* ", "+ ", "1. ", "> * "])
func dropsAListMarkedKeyWhenTheCapLandsRightAfterTheMarker(marker: String) {
    var limits = roomyLimits
    limits.maxCharacters = 5 + marker.count + 64 + marker.count + 64 + marker.count
    let window = FakeNode.group([
        .text("Keys:"), .text("\(marker)\(keyLine)"), .text("\(marker)\(keyLine.lowercased())"),
        .text("\(marker)-----END RSA PRIVATE KEY-----"),
    ])
    #expect(TextWalker(limits: limits).collectText(from: window) == "Keys:")
}

@Test func keepsAShortLineAboveASpacesOnlyRowAtTheCap() {
    var lines = ["Thanks", "   "]
    TextWalker.dropUnfinishedKeyTail(from: &lines)
    #expect(lines.joined(separator: "\n") == "Thanks\n   ")
}

@Test func keepsShortListLinesAtTheCap() {
    var limits = roomyLimits
    limits.maxCharacters = 13
    let window = FakeNode.group([.text("- Inbox"), .text("- Sent"), .text("- Archive")])
    #expect(TextWalker(limits: limits).collectText(from: window) == "- Inbox\n- Sent")
}

@Test func dropsAKeyIndentedWithNoBreakSpacesWhenTheCapCutsItsEndLine() {
    let indent = "\u{00A0}\u{00A0}"
    var lines = ["Intro", indent + keyLine, indent + keyLine, indent + "-----END RSA"]
    TextWalker.dropUnfinishedKeyTail(from: &lines)
    #expect(lines == ["Intro"])
}

@Test func keepsAShortQuotedLineAboveABareQuoteMarkerAtTheCap() {
    var limits = roomyLimits
    let reply = ["> Hi,", "> Sure", "> thanks", "> Bob Smith"].joined(separator: "\n")
    limits.maxCharacters = 10 + 24
    let window = FakeNode.group([
        .text("Bob wrote:"), FakeNode(role: "AXTextArea", value: reply),
    ])
    let expected = "Bob wrote:\n> Hi,\n> Sure\n> thanks"
    #expect(TextWalker(limits: limits).collectText(from: window) == expected)
}

@Test func keepsAKeyThatEndsInDigitsWholeAtTheCap() {
    var limits = roomyLimits
    limits.maxCharacters = 25
    let window = FakeNode.group([.text("aws AKIAZ5ABCDEFGH123456 next")])
    let text = TextWalker(limits: limits).collectText(from: window)
    #expect(text == "aws AKIAZ5ABCDEFGH123456")
}

@Test func keepsAKeyThatExactlyFillsTheCap() {
    var limits = roomyLimits
    limits.maxCharacters = 20
    let window = FakeNode.group([.text("AKIAZ5ABCDEFGH123456")])
    #expect(TextWalker(limits: limits).collectText(from: window) == "AKIAZ5ABCDEFGH123456")
}

@Test func dropTrailingDigitsKeepsWordsBeforeTheNumber() {
    var lines = ["Total", "Paid 12.50 -", "4111 1111"]
    TextWalker.dropTrailingDigits(from: &lines)
    #expect(lines == ["Total", "Paid"])
}

@Test func dropsACardGluedToALabelAtTheCap() {
    var limits = roomyLimits
    limits.maxCharacters = 20
    let window = FakeNode.group([.text("Card:4111-1111-1111-"), .text("1111")])
    #expect(TextWalker(limits: limits).collectText(from: window) == "Card:")
}

@Test func dropTrailingDigitsKeepsKeysURLsAndVersionsWhole() {
    let examples = [
        "id AKIAZ5ABCDEFGH123456", "-----END RSA PRIVATE KEY-----", "v1.5", "x_12345",
        "https://user:hunter2@10.0.0.1", "Bearer a1b2c3d4-1234-5678-9012-345678901234",
        "Basic dXNlcjpwYXNz/123", "whsec_abc+def=123", "id=12345",
        "Bearer AbCdEfGh/1234-5678", "?token=abc/1.2", "api_key=Xy7Qp2Lm/2024-12-10",
    ]
    for line in examples {
        var lines = [line]
        TextWalker.dropTrailingDigits(from: &lines)
        #expect(lines == [line])
    }
}

@Test func dropTrailingDigitsDropsANumberAfterASymbol() {
    var lines = ["Paid:12.50", "Order #4111-1111"]
    TextWalker.dropTrailingDigits(from: &lines)
    #expect(lines == ["Paid:12.50", "Order #"])
}

@Test func dropsACardAfterAnEqualsOrSlashAtTheCap() {
    var limits = roomyLimits
    limits.maxCharacters = 20
    for label in ["Card=", "Card/"] {
        let window = FakeNode.group([.text("\(label)4111-1111-1111-"), .text("1111")])
        #expect(TextWalker(limits: limits).collectText(from: window) == "")
    }
}

@Test func dropsTheWholeTokenWhenACardLikeRunEndsItAtTheCap() {
    let examples = [
        "Bearer abcdef/1234-5678-90", "secret_key=abcdefgh/1234-5678-9012",
        "https://x.io/cb?token=abc/1234-5678-9012",
    ]
    for line in examples {
        var lines = ["Inbox", line]
        TextWalker.dropTrailingDigits(from: &lines)
        let kept = lines.joined(separator: "\n")
        #expect(["Inbox", "Inbox\nBearer "].contains(kept), "\(line) became \(kept)")
    }
}

@Test func neverSplitsALongSecretAtTheCap() {
    var limits = roomyLimits
    limits.maxCharacters = 12
    let key = "sk-live-abcdefghijklmnop"
    let window = FakeNode.group([.text("key: \(key) end")])
    let text = TextWalker(limits: limits).collectText(from: window)
    #expect(text == "key:")
    #expect(!text.contains("sk-"))
}

@Test func keepsALineThatExactlyFillsTheCap() {
    var limits = roomyLimits
    limits.maxCharacters = 10
    let window = FakeNode.group([.text("abcde"), .text("fghij"), .text("klmno")])
    #expect(TextWalker(limits: limits).collectText(from: window) == "abcde\nfghij")
}

@Test func dropsACardThatExactlyFillsTheCap() {
    var limits = roomyLimits
    limits.maxCharacters = 16
    let window = FakeNode.group([
        .text("Card"), .text("4111"), .text("1112"), .text("1113"), .text("1114"),
    ])
    #expect(TextWalker(limits: limits).collectText(from: window) == "Card")
}

@Test func cutAtWordBoundaryKeepsAWordThatEndsAtTheCut() {
    #expect(TextWalker.cutAtWordBoundary("abc def ghi", maxLength: 7) == "abc def")
    #expect(TextWalker.cutAtWordBoundary("abc def ghi", maxLength: 6) == "abc")
    #expect(TextWalker.cutAtWordBoundary("abcdefghi", maxLength: 5) == nil)
    #expect(TextWalker.cutAtWordBoundary("abc", maxLength: 0) == nil)
}

@Test func stopsWhenTimeRunsOut() {
    var limits = roomyLimits
    limits.maxDuration = .milliseconds(35)
    let walker = TextWalker(limits: limits, now: FakeClock().tick)
    let window = FakeNode.group((1...10).map { .text("line \($0)") })
    #expect(walker.collectText(from: window) == "line 1\nline 2")
}

private final class FakeClock {
    private var current = ContinuousClock.now

    func tick() -> ContinuousClock.Instant {
        current += .milliseconds(10)
        return current
    }
}

@Test func readsEachRoleOnceBecauseEveryReadIsACallIntoTheApp() {
    let heading = FakeNode(role: "AXHeading", title: "Inbox")
    let text = FakeNode.text("Lunch on Friday?")
    let field = FakeNode(role: "AXTextField", value: "Sounds good")
    let window = FakeNode.group([heading, text, field])

    _ = TextWalker(limits: roomyLimits).collectText(from: window)

    #expect([window, heading, text, field].map(\.roleReads) == [1, 1, 1, 1])
}

@Test func readsEachRoleAndItsChildrenInOneCallIntoTheApp() {
    let heading = FakeNode(role: "AXHeading", title: "Inbox")
    let text = FakeNode.text("Lunch on Friday?")
    let window = FakeNode.group([heading, text])

    #expect(TextWalker(limits: roomyLimits).collectText(from: window) == "Inbox\nLunch on Friday?")
    #expect([window, heading, text].map(\.nodeReads) == [1, 1, 1])
    #expect([window, heading, text].map(\.childrenReads) == [0, 0, 0])

    let address = "https://garden.example/board"
    let area = FakeNode(role: "AXWebArea", url: address, children: [.text("Synthetic body")])
    let browser = FakeNode(role: "AXWindow", children: [area])
    let page = TextWalker(limits: roomyLimits).browserText(from: browser, address: address)
    #expect(page.walk.text == "Synthetic body")
    #expect([browser, area].map(\.childrenReads) == [0, 1])
}

@Test func aDepthCutMarksTheWalkStoppedEarly() {
    var limits = roomyLimits
    limits.maxDepth = 2
    let window = FakeNode.group([
        .text("level 1"),
        .group([.text("level 2"), .group([.text("level 3")])]),
    ])
    let walk = TextWalker(limits: limits).walkText(from: window)
    #expect(walk.text == "level 1\nlevel 2")
    #expect(walk.stoppedEarly)
}

@Test func aCharacterCutMarksTheWalkStoppedEarly() {
    var limits = roomyLimits
    limits.maxCharacters = 8
    let window = FakeNode.group([.text("abcde"), .text("fghij"), .text("klmno")])
    let walk = TextWalker(limits: limits).walkText(from: window)
    #expect(walk.text == "abcde")
    #expect(walk.stoppedEarly)
}

@Test func aWalkWithinEveryLimitIsNotStoppedEarly() {
    let window = FakeNode.group([
        .text("level 1"),
        .group([.text("level 2"), .group([.text("level 3")])]),
    ])
    let walk = TextWalker(limits: roomyLimits).walkText(from: window)
    #expect(walk.text == "level 1\nlevel 2\nlevel 3")
    #expect(!walk.stoppedEarly)
}

@Test func onlyAWindowOverTheLengthLimitsIsTooLong() {
    let window = FakeNode.group((1...10).map { .text("line \($0)") })
    #expect(!TextWalker(limits: roomyLimits).walkText(from: window).isTooLong)

    var fewCharacters = roomyLimits
    fewCharacters.maxCharacters = 20
    #expect(TextWalker(limits: fewCharacters).walkText(from: window).isTooLong)

    var fewNodes = roomyLimits
    fewNodes.maxNodes = 3
    #expect(TextWalker(limits: fewNodes).walkText(from: window).isTooLong)

    var shortTime = roomyLimits
    shortTime.maxDuration = .milliseconds(35)
    let slow = TextWalker(limits: shortTime, now: FakeClock().tick).walkText(from: window)
    #expect(slow.stoppedEarly)
    #expect(!slow.isTooLong)

    let address = "https://garden.example/board"
    let area = FakeNode(role: "AXWebArea", url: address, children: [window])
    let browser = FakeNode(role: "AXWindow", children: [area])
    let long = TextWalker(limits: fewCharacters).browserText(from: browser, address: address)
    let short = TextWalker(limits: roomyLimits).browserText(from: browser, address: address)
    #expect(long.walk.isTooLong)
    #expect(!short.walk.isTooLong)
}
