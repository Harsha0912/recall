import Foundation

/// Decides which screen moments Recall must never save.
///
/// We check this before redaction and before storage, so excluded text is
/// dropped right away and never written anywhere.
public struct ExclusionList: Equatable, Codable, Sendable {
    /// Apps to skip, by bundle ID (for example `com.1password.1password`).
    /// Matching ignores upper and lower case, like macOS does for bundle IDs.
    /// A browser's installed web apps use the browser's ID plus `.app.`
    /// (Chromium) or `.WebApp.` (Safari) and an app ID, so skipping
    /// `com.google.Chrome` skips its web apps too.
    public var bundleIDs: Set<String>

    /// Websites to skip. `bank.com` blocks `bank.com` and every subdomain,
    /// such as `www.bank.com`, but not `notbank.com`. Users add their own
    /// entries in `config.json` (see `UserSettings`).
    public var hosts: [String]

    /// Words that show up in the title of a private browser window.
    /// Matching ignores upper and lower case, but not accents.
    ///
    /// Known gap: the title is the only signal we use. Safari ships the
    /// strings "%@, Private Browsing" and "Private Browsing (window title)",
    /// which hints that it adds "Private Browsing" to the title the
    /// accessibility API reports, but nobody has opened a Safari private
    /// window to check. Brave's words come from its string files, but nobody
    /// has opened a Brave private window to check either. A private window
    /// whose title lacks these words is captured like any other window.
    /// README.md lists this gap.
    public var privateWindowMarkers: [String]

    public init(bundleIDs: Set<String>, hosts: [String], privateWindowMarkers: [String]) {
        self.bundleIDs = bundleIDs
        self.hosts = hosts
        self.privateWindowMarkers = privateWindowMarkers
    }

    /// A safe starting list: password managers, a few banking and health
    /// sites, and the private window titles of the common browsers.
    public static let defaults = ExclusionList(
        bundleIDs: defaultBundleIDs,
        hosts: defaultHosts,
        privateWindowMarkers: defaultPrivateWindowMarkers
    )

    /// Returns why this moment must not be saved, or nil when it is fine to keep.
    ///
    /// The app check runs first because it needs no window title or URL, so a
    /// password manager is dropped even when its window cannot be read.
    public func exclusionReason(
        bundleID: String,
        windowTitle: String,
        url: String?
    ) -> ExclusionReason? {
        if excludesApp(bundleID: bundleID) {
            return .blockedApp(bundleID: bundleID)
        }
        if isPrivateWindow(title: windowTitle) {
            return .privateWindow
        }
        if let host = blockedHost(for: url) {
            return .blockedHost(host)
        }
        return nil
    }

    func excludesApp(bundleID: String) -> Bool {
        let wanted = bundleID.lowercased()
        return bundleIDs.contains { excluded in
            let lowered = excluded.lowercased()
            return wanted == lowered || wanted.hasPrefix(lowered + ".app.")
                || wanted.hasPrefix(lowered + ".webapp.")
        }
    }

    func isPrivateWindow(title: String) -> Bool {
        privateWindowMarkers.contains { marker in
            title.localizedCaseInsensitiveContains(marker)
        }
    }

    /// The list entry that blocks this URL, if any.
    ///
    /// Entries are typed by people, so each one is cleaned up first (see
    /// `normalizedEntry`). An entry that is empty after cleanup blocks nothing.
    private func blockedHost(for url: String?) -> String? {
        // `URL` percent-encodes a Unicode host, as in an address typed from
        // the address bar, so decode it to compare it like an entry.
        guard let url = url.flatMap(URL.init(string:)),
            let rawHost = url.host(percentEncoded: false) ?? url.host()
        else {
            return nil
        }
        let host = Self.normalized(rawHost)
        return hosts.first { entry in
            let blockedHost = Self.normalizedEntry(entry)
            guard !blockedHost.isEmpty else { return false }
            return host == blockedHost || host.hasSuffix("." + blockedHost)
        }
    }

    /// Turns a typed entry into a bare host, so these all mean `bank.com`:
    /// `https://bank.com`, `bank.com/`, `bank.com/login`, `*.bank.com`,
    /// `.bank.com`, `bank.com:443`, ` Bank.com. ` and `user@bank.com`.
    static func normalizedEntry(_ entry: String) -> String {
        var host = Substring(entry.trimmingCharacters(in: .whitespacesAndNewlines))
        let isPathCharacter: (Character) -> Bool = { "/?#".contains($0) }
        // Only a `://` before any path counts as the scheme, so the
        // `https://` in `bank.com/go?to=https://other.com` is left alone.
        if let scheme = host.range(of: "://"),
            !host[..<scheme.lowerBound].contains(where: isPathCharacter)
        {
            host = host[scheme.upperBound...]
        }
        if let end = host.firstIndex(where: isPathCharacter) {
            host = host[..<end]
        }
        if let at = host.lastIndex(of: "@") {
            host = host[host.index(after: at)...]
        }
        if host.hasPrefix("[") {
            // IPv6 address such as [::1]:8080. URL.host() drops the brackets.
            if let close = host.firstIndex(of: "]") {
                host = host[host.index(after: host.startIndex)..<close]
            }
        } else if let colon = host.firstIndex(of: ":") {
            host = host[..<colon]
        }
        host = host.drop(while: { $0 == "*" }).drop(while: { $0 == "." })
        return normalized(String(host))
    }

    /// Lowercases a host, drops trailing dots and writes non-ASCII labels in
    /// Punycode. `chase.com.` with a trailing dot is the same host as
    /// `chase.com` to DNS and the browser. Browsers report `bücher.de` as
    /// `xn--bcher-kva.de`, but people type it the way the address bar shows it.
    private static func normalized(_ host: String) -> String {
        var host = host.lowercased().precomposedStringWithCanonicalMapping
        // IDNA reads the ideographic and fullwidth full stops as dots.
        for fullStop in ["\u{3002}", "\u{FF0E}", "\u{FF61}"] {
            host = host.replacingOccurrences(of: fullStop, with: ".")
        }
        while host.hasSuffix(".") {
            host.removeLast()
        }
        let labels = host.split(separator: ".", omittingEmptySubsequences: false).map { label in
            label.allSatisfy(\.isASCII) ? String(label) : "xn--" + punycode(label)
        }
        return labels.joined(separator: ".")
    }

    /// Encodes one label with the Punycode algorithm from RFC 3492, section 6.3.
    /// Foundation has no public call for this on macOS 14.
    private static func punycode(_ label: Substring) -> String {
        let base = 36
        let codePoints = label.unicodeScalars.map { Int($0.value) }
        // DNS labels are at most 63 characters, and capping the length keeps
        // the sums below from overflowing on a very long junk label.
        guard codePoints.count <= 63 else {
            return String(label)
        }
        var output = ""
        for scalar in label.unicodeScalars where scalar.isASCII {
            output.unicodeScalars.append(scalar)
        }
        let basicCount = output.unicodeScalars.count
        if basicCount > 0 {
            output += "-"
        }
        var handledCount = basicCount
        var n = 128
        var delta = 0
        var bias = 72
        while handledCount < codePoints.count {
            let next = codePoints.filter { $0 >= n }.min() ?? n
            delta += (next - n) * (handledCount + 1)
            n = next
            for codePoint in codePoints {
                if codePoint < n {
                    delta += 1
                }
                if codePoint == n {
                    var q = delta
                    var k = base
                    while true {
                        let t = k <= bias ? 1 : (k >= bias + 26 ? 26 : k - bias)
                        if q < t {
                            break
                        }
                        output.append(punycodeDigit(t + (q - t) % (base - t)))
                        q = (q - t) / (base - t)
                        k += base
                    }
                    output.append(punycodeDigit(q))
                    bias = punycodeBias(
                        delta: delta,
                        pointCount: handledCount + 1,
                        isFirst: handledCount == basicCount
                    )
                    delta = 0
                    handledCount += 1
                }
            }
            delta += 1
            n += 1
        }
        return output
    }

    /// The bias adaptation function from RFC 3492, section 6.1.
    private static func punycodeBias(delta: Int, pointCount: Int, isFirst: Bool) -> Int {
        var delta = isFirst ? delta / 700 : delta / 2
        delta += delta / pointCount
        var k = 0
        while delta > 455 {
            delta /= 35
            k += 36
        }
        return k + (36 * delta) / (delta + 38)
    }

    /// Digits 0 to 25 are `a` to `z`, and 26 to 35 are `0` to `9`.
    private static func punycodeDigit(_ digit: Int) -> Character {
        let ascii = digit < 26 ? 97 + digit : 22 + digit
        return Character(Unicode.Scalar(UInt8(ascii)))
    }
}
