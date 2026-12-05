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
        "com.duckduckgo.mobile.ios",
        "app.zen-browser.zen",
        "com.kagi.kagimacOS",
    ]

    public static let browserBundleIDPrefixes: [String] = [
        "com.apple.Safari.WebApp.",
        "com.google.Chrome.app.",
    ]

    static let addressBarLabels: Set<String> = [
        "Address and search bar",
        "Smart Search Field",
        "Search or enter address",
    ]

    static let internalSchemes: Set<String> = [
        "chrome", "about", "edge", "brave", "vivaldi", "opera", "arc", "devtools",
        "chrome-search", "chrome-untrusted",
    ]

    static let sourceViewPrefix = "view-source:"

    public var maxNodes = 2000
    public var maxDuration: Duration = .milliseconds(200)
    var now: @Sendable () -> ContinuousClock.Instant = { ContinuousClock.now }

    public init() {}

    public static func isBrowser(bundleID: String) -> Bool {
        let wanted = bundleID.lowercased()
        return browserBundleIDs.contains { $0.lowercased() == wanted }
            || browserBundleIDPrefixes.contains { wanted.hasPrefix($0.lowercased()) }
    }

    public func url<Node: AccessibilityNode>(in window: Node) -> String? {
        page(in: window).address
    }

    public func page<Node: AccessibilityNode>(in window: Node) -> BrowserPage {
        if let address = webAddress(window.document) {
            return .address(address)
        }
        let deadline = now() + maxDuration
        var queue = [window]
        var next = 0
        var addressBar: Node?
        var everyPageIsInternal = true
        while next < queue.count && next < maxNodes && now() < deadline {
            let node = queue[next]
            next += 1
            if node.isSecureTextField {
                continue
            }
            if node.role == AccessibilityRole.webArea {
                if let address = webAddress(node.url) {
                    return .address(address)
                }
                everyPageIsInternal = everyPageIsInternal && isInternalOrSource(node.url)
            }
            if addressBar == nil && isAddressBar(node) {
                addressBar = node
            }
            queue.append(contentsOf: node.children)
        }
        guard let addressBar, let text = addressBar.value else {
            return .unread
        }
        if let address = addressBarText(text) {
            return .address(address)
        }
        guard next == queue.count, everyPageIsInternal else {
            return .unread
        }
        if text.isEmpty || text == addressBar.placeholder {
            return .internalPage
        }
        return internalOrSource(text)
    }

    private func internalOrSource(_ text: String) -> BrowserPage {
        guard text.lowercased().hasPrefix(Self.sourceViewPrefix) else {
            return isInternal(text) ? .internalPage : .unread
        }
        let target = String(text.dropFirst(Self.sourceViewPrefix.count))
        if isInternal(target) {
            return .internalPage
        }
        return addressBarText(target).map(BrowserPage.sourceView) ?? .unread
    }

    private func isInternalOrSource(_ candidate: String?) -> Bool {
        guard let candidate else {
            return false
        }
        return candidate.lowercased().hasPrefix(Self.sourceViewPrefix) || isInternal(candidate)
    }

    private func isInternal(_ text: String) -> Bool {
        guard !text.contains(where: \.isWhitespace), let colon = text.firstIndex(of: ":") else {
            return false
        }
        return Self.internalSchemes.contains(text[..<colon].lowercased())
    }

    private func isAddressBar<Node: AccessibilityNode>(_ node: Node) -> Bool {
        node.role == AccessibilityRole.textField && Self.addressBarLabels.contains(node.label ?? "")
    }

    private func addressBarText(_ text: String) -> String? {
        guard !text.isEmpty, !text.contains(" ") else {
            return nil
        }
        if let address = webAddress(text) {
            return address
        }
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

public enum BrowserPage: Hashable, Sendable {
    case address(String)
    case internalPage
    case sourceView(String)
    case unread

    public var address: String? {
        guard case .address(let address) = self else {
            return nil
        }
        return address
    }
}
