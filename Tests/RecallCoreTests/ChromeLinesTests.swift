import Testing

@testable import RecallCore

private let toolbar = ["File", "Edit", "Back", "Reload"]

private func screens(_ count: Int, extra: (Int) -> [String] = { _ in [] }) -> [String] {
    (0..<count).map { index in
        (toolbar + ["Content line number \(index)"] + extra(index)).joined(separator: "\n")
    }
}

@Test func findsToolbarLinesThatRepeatOnEveryScreen() {
    #expect(ChromeLines.detect(screens(10)) == Set(toolbar))
}

@Test func skipsLongRepeatedLines() {
    let long = String(repeating: "x", count: 40)
    let found = ChromeLines.detect(screens(10) { _ in [long] })

    #expect(!found.contains(long))
    #expect(found == Set(toolbar))
}

@Test func skipsLinesInOnlyHalfTheScreens() {
    let found = ChromeLines.detect(screens(10) { $0.isMultiple(of: 2) ? ["Sidebar"] : [] })

    #expect(!found.contains("Sidebar"))
}

@Test func needsAtLeastFiveScreens() {
    #expect(ChromeLines.detect(screens(4)).isEmpty)
}

@Test func countsALineOncePerScreen() {
    let found = ChromeLines.detect(screens(10) { $0 < 5 ? ["Twice", "Twice"] : [] })

    #expect(!found.contains("Twice"))
}

@Test func stripRemovesChromeAndKeepsContentInOrder() {
    let text = """
        File
          Edit
        First paragraph
        Back
        Second paragraph
        """

    let stripped = ChromeLines.strip(text, chrome: Set(toolbar))

    #expect(stripped == "First paragraph\nSecond paragraph")
}
