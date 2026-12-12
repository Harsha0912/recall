import Testing

@testable import RecallCore

private func pick<T>(_ items: [T], _ rng: inout SeededGenerator) -> T {
    items[Int.random(in: 0..<items.count, using: &rng)]
}

private func label(_ rng: inout SeededGenerator, length: ClosedRange<Int> = 1...8) -> String {
    let letters = Array("abcdefghijklmnopqrstuvwxyz0123456789")
    return String((0..<Int.random(in: length, using: &rng)).map { _ in pick(letters, &rng) })
}

private func randomCase(_ text: String, _ rng: inout SeededGenerator) -> String {
    text.map { $0.isASCII && Bool.random(using: &rng) ? $0.uppercased() : String($0) }.joined()
}

private let queryPieces: [(text: String, forms: [String])] = [
    ("g", ["g", "%67"]), ("Z", ["Z", "%5A"]), ("x", ["x"]), (" ", ["+", "%20"]), ("+", ["%2B"]),
    ("%", ["%", "%25"]), ("&", ["%26"]), ("=", ["%3D"]), ("é", ["%C3%A9"]),
    ("🎉", ["%F0%9F%8E%89"]),
]

private func googleHost(_ rng: inout SeededGenerator) -> String {
    let ending = pick(
        ["com", "cat", label(&rng, length: 2...2), "co." + label(&rng, length: 2...2)]
            + ["com." + label(&rng, length: 2...2)],
        &rng
    )
    return pick(["", "www.", "news.", "a.b."], &rng) + "google." + ending
}

private func lookalikeGoogleHost(_ rng: inout SeededGenerator) -> String {
    let word = label(&rng, length: 3...6)
    let tld = ["com", "cat"].contains(word) ? "evil" : word
    return pick(
        [
            "google." + tld, "google.com." + tld, "google." + tld + ".uk",
            "google.com." + tld + ".net", "mygoogle.com", "google-" + tld + ".com",
        ],
        &rng
    )
}

@Test(arguments: 1...200) func webSearchReadsTheTypedWords(seed: UInt64) {
    var rng = SeededGenerator(seed: seed &* 0x9E37_79B9_7F4A_7C15)
    let chosen = (0..<Int.random(in: 0...12, using: &rng)).map { _ in pick(queryPieces, &rng) }
    let typed = chosen.map(\.text).joined()
    let encoded = chosen.map { pick($0.forms, &rng) }.joined()
    let site = pick(WebSearch.sites, &rng)
    let host = site.host == "google.com" ? googleHost(&rng) : pick(["", "www."], &rng) + site.host
    let url = "https://\(randomCase(host, &rng))\(site.path)?hl=en&\(site.parameter)=\(encoded)"
    let words = typed.split(whereSeparator: \.isWhitespace).joined(separator: " ")
    #expect(WebSearch.query(in: url) == (words.isEmpty ? nil : words), "\(url)")
    let lookalike = "https://\(lookalikeGoogleHost(&rng))/search?q=\(encoded)"
    #expect(WebSearch.query(in: lookalike) == nil, "\(lookalike)")
}

private let unicodeLabels = [
    ("bücher", "xn--bcher-kva"), ("münchen", "xn--mnchen-3ya"), ("日本", "xn--wgv71a"),
    ("café", "xn--caf-dma"),
]

@Test(arguments: 1...200) func blockedSiteEntryBlocksItsHostOnly(seed: UInt64) {
    var rng = SeededGenerator(seed: seed &* 0x9E37_79B9_7F4A_7C15)
    var typedLabels = (0..<Int.random(in: 1...3, using: &rng)).map { _ in label(&rng) }
    var wireLabels = typedLabels
    if Bool.random(using: &rng) {
        let (typed, wire) = pick(unicodeLabels, &rng)
        typedLabels.insert(typed, at: 0)
        wireLabels.insert(wire, at: 0)
    }
    let tld = pick(["com", "net", "de", "io"], &rng)
    let typedHost = (typedLabels + [tld]).joined(separator: ".")
    let host = (wireLabels + [tld]).joined(separator: ".")
    let entry =
        pick(["", " ", "https://", "HTTP://"], &rng) + pick(["", "user@"], &rng)
        + pick(["", "*.", "."], &rng) + randomCase(typedHost, &rng) + pick(["", "."], &rng)
        + pick(["", ":443"], &rng) + pick(["", "/", "/login?next=a", "#top", " "], &rng)
    let list = ExclusionList(bundleIDs: [], hosts: [entry], privateWindowMarkers: [])
    func reason(_ urlHost: String) -> ExclusionReason? {
        let url =
            pick(["https://", "http://"], &rng) + urlHost + pick(["", ":8443"], &rng)
            + pick(["", "/", "/a/b?c=d#e"], &rng)
        return list.exclusionReason(bundleID: "com.example.browser", windowTitle: "", url: url)
    }
    let subdomain = pick(["", "www.", label(&rng) + ".", "a.b."], &rng)
    let lookalikes = [
        "evil-" + host, "evil" + host, host + ".evil.net", host + "-evil.com", host + "x",
        host.split(separator: ".").dropFirst().joined(separator: "."),
    ]
    let blocked = randomCase(subdomain + pick([host, typedHost], &rng), &rng)
    #expect(reason(blocked) == .blockedHost(entry), "\(entry) \(blocked)")
    for lookalike in lookalikes {
        #expect(reason(lookalike) == nil, "\(entry) \(lookalike)")
    }
}

@Test(arguments: 1...200) func blockedAppCoversItsWebAppsOnly(seed: UInt64) {
    var rng = SeededGenerator(seed: seed &* 0x9E37_79B9_7F4A_7C15)
    let browser = "com." + label(&rng) + "." + label(&rng)
    let list = ExclusionList(
        bundleIDs: [randomCase(browser, &rng)],
        hosts: [],
        privateWindowMarkers: []
    )
    let app = label(&rng)
    let covered = [browser, browser + ".app." + app, browser + ".WebApp." + app]
    let lookalikes = [
        browser + app, browser + ".helper", browser + ".app", browser + ".apps." + app,
        "x" + browser,
    ]
    for bundleID in covered.map({ randomCase($0, &rng) }) {
        #expect(
            list.exclusionReason(bundleID: bundleID, windowTitle: "", url: nil)
                == .blockedApp(bundleID: bundleID),
            "\(browser) \(bundleID)"
        )
    }
    for bundleID in lookalikes {
        #expect(
            list.exclusionReason(bundleID: bundleID, windowTitle: "", url: nil) == nil,
            "\(browser) \(bundleID)"
        )
    }
}
