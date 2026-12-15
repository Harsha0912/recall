import Foundation
import Testing

@testable import RecallCore

@Test func carriedMasksFollowIntersectingAndEarlierRuleReplacements() {
    let redactor = Redactor(rules: [
        RedactionRule(name: "First", label: "a", regex: "123|mnop"),
        RedactionRule(name: "Next", label: "b", regex: "defghij"),
    ])
    let carried = ["abcd", "hijk", "klm"].map { Redactor.Secret(text: $0, mask: "•") }
    let actual = redactor.redact("📄 123 abcdefghijklmnop end", carrying: carried)
    #expect(actual == "📄 [REDACTED:a] • end")
}

@Test func overlappingAndRepeatedCarriedMasksKeepNeighboringText() {
    let redactor = Redactor(rules: [])
    let carried = ["aba", "bab", "yz"].map { Redactor.Secret(text: $0, mask: "•") }
    #expect(redactor.redact("abababa • yz!yz", carrying: carried) == "• • •!•")
}

@Test func carriedMaskFindsOverlappingComposedCharacters() {
    let redactor = Redactor(rules: [])
    let carried = [Redactor.Secret(text: "🗂️🗂️", mask: "•")]
    #expect(redactor.redact("🗂️🗂️🗂️ ok", carrying: carried) == "• ok")
}

@Test func duplicatedSecretsUseTheFirstMask() {
    let redactor = Redactor(rules: [])
    let carried = [
        Redactor.Secret(text: "repeated", mask: "first"),
        Redactor.Secret(text: "repeated", mask: "second"),
    ]
    #expect(redactor.redact("repeated repeated", carrying: carried) == "first first")
}
