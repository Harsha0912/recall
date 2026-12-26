import RecallCore
import Testing

@testable import RecallScreen

private func saved(_ rows: [String]) -> String {
    let instant = ContinuousClock.now
    let walker = TextWalker(limits: .standard, now: { instant })
    return Redactor().redact(walker.collectText(from: FakeNode.group(rows.map(FakeNode.text))))
}

private func keyLine(_ letter: String) -> String {
    String(repeating: "MIIEowIBAAKCAQE" + letter, count: 4)
}

@Test func aSecondPuTTYKeyWithAsManyLinesIsMasked() {
    let text = saved([
        "Private-Lines: 1", keyLine("B"), "Private-MAC: ab12",
        "Private-Lines: 1", keyLine("C"), "Private-MAC: cd34",
        "Done",
    ])
    #expect(!text.contains("MIIE"), "\(text)")
    #expect(text.hasSuffix("Done"))
}

@Test func aRepeatedLastLineOfAKeyStillMasksTheLinesAboveIt() {
    let end = "-----END RSA PRIVATE KEY-----"
    let text = saved([
        "Notes", "-----BEGIN RSA PRIVATE KEY-----", keyLine("B"), end,
        "Then", keyLine("C"), "AbC9xyz=", end,
    ])
    #expect(!text.contains("MIIE"), "\(text)")
    #expect(!text.contains("AbC9"), "\(text)")
}

@Test(arguments: [
    ["6304", "1000", "1000", "1000", "205"],
    ["3056", "100002", "3056"],
])
func rarerCardLayoutsWithARepeatedGroupAreMasked(boxes: [String]) {
    #expect(saved(["Paid"] + boxes + ["Total"]) == "Paid\n[REDACTED:card]\nTotal")
}
