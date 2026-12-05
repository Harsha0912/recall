public struct BrowserURLReader: Sendable {
    public static let browserBundleIDs: Set<String> = [
        "com.apple.Safari",
        "com.apple.SafariTechnologyPreview",
        "com.google.Chrome",
        "com.google.Chrome.beta",
        "com.google.Chrome.dev",
        "com.google.Chrome.canary",
        "org.chromium.Chromium",
        "company.thebrowser.Browser",
        "company.thebrowser.dia",
        "com.microsoft.edgemac",
        "com.microsoft.edgemac.Beta",
        "com.microsoft.edgemac.Dev",
        "com.microsoft.edgemac.Canary",
        "com.brave.Browser",
        "com.brave.Browser.beta",
        "com.brave.Browser.nightly",
        "com.vivaldi.Vivaldi",
        "com.operasoftware.Opera",
        "com.operasoftware.OperaGX",
        "org.mozilla.firefox",
        "org.mozilla.firefoxdeveloperedition",
        "org.mozilla.nightly",
        "org.torproject.torbrowser",
        "com.duckduckgo.macos.browser",
        "com.duckduckgo.mobile.ios",  // DuckDuckGo from the Mac App Store
        "app.zen-browser.zen",
        "com.kagi.kagimacOS",
    ]

    /// Starts of bundle IDs that browsers give the web apps they make: Safari's
    /// "Add to Dock" apps and Chrome's installed sites. Each app gets its own
    /// ID, so we cannot list them one by one.
    public static let browserBundleIDPrefixes: [String] = [
        "com.apple.Safari.WebApp.",
        "com.google.Chrome.app.",
    ]

    /// Labels browsers give their address bar. Used only when the page itself
    /// does not report an address.
    static let addressBarLabels: Set<String> = [
        "Address and search bar",
        "Smart Search Field",
        "Search or enter address",
    ]

    public var maxNodes = 2000
    public var maxDuration: Duration = .milliseconds(200)
    var now: @Sendable () -> ContinuousClock.Instant = { ContinuousClock.now }

    public init() {}

    /// Bundle IDs ignore case on macOS, so `com.Google.Chrome` counts too.
    /// Web apps made by a browser count as that browser.
    public static func isBrowser(bundleID: String) -> Bool {
        let wanted = bundleID.lowercased()
        return browserBundleIDs.contains { $0.lowercased() == wanted }
            || browserBundleIDPrefixes.contains { wanted.hasPrefix($0.lowercased()) }
    }

    public func url<Node: AccessibilityNode>(in window: Node) -> String? {
        if let address = webAddress(window.document) {
            return address
        }
        let deadline = now() + maxDuration
        var queue = [window]
        var next = 0
        var addressBar: Node?
        while next < queue.count && next < maxNodes && now() < deadline {
            let node = queue[next]
            next += 1
            if node.isSecureTextField {
                continue
            }
            if node.role == AccessibilityRole.webArea, let address = webAddress(node.url) {
                return address
            }
            if addressBar == nil && isAddressBar(node) {
                addressBar = node
            }
            queue.append(contentsOf: node.children)
        }
        return addressBar.flatMap(addressBarText)
    }

    private func isAddressBar<Node: AccessibilityNode>(_ node: Node) -> Bool {
        node.role == AccessibilityRole.textField && Self.addressBarLabels.contains(node.label ?? "")
    }

    private func addressBarText<Node: AccessibilityNode>(_ addressBar: Node) -> String? {
        guard let text = addressBar.value, !text.isEmpty, !text.contains(" ") else {
            return nil
        }
        if let address = webAddress(text) {
            return address
        }
        // Browsers often hide the scheme in the address bar ("github.com/...").
        // A colon in the host may only start a port, so browser pages such as
        // "chrome://password-manager" or Firefox's "about:logins" are dropped.
        let host = text.prefix { !"/?#".contains($0) }
        if let colon = host.firstIndex(of: ":") {
            let port = host[host.index(after: colon)...]
            guard !port.isEmpty, port.allSatisfy({ $0.isASCII && $0.isNumber }) else {
                return nil
            }
        }
        return "https://" + text
    }

    private func webAddress(_ candidate: String?) -> String? {
        guard let candidate else {
            return nil
        }
        let isWeb = candidate.hasPrefix("https://") || candidate.hasPrefix("http://")
        return isWeb ? candidate : nil
    }
}
