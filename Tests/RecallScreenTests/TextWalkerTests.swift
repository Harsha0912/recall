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

@Test func stopsAtMaxCharactersAndCutsTheLastLine() {
    var limits = roomyLimits
    limits.maxCharacters = 8
    let window = FakeNode.group([.text("abcde"), .text("fghij"), .text("klmno")])
    #expect(TextWalker(limits: limits).collectText(from: window) == "abcde\nfgh")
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
