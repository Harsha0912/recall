/// Finds the address of the page shown in a browser window.
///
/// It reads the accessibility tree instead of asking the browser through
/// AppleScript. AppleScript would need a separate Automation permission for
/// every browser, and Firefox does not support it at all.
public struct BrowserURLReader: Sendable {
    /// Bundle IDs of the browsers we read addresses from. Other apps can hold
    /// web views too (Slack, Notion), but their web addresses are internal and
    /// not useful to search.
    public static let browserBundleIDs: Set<String> = [
        "com.apple.Safari",
        "com.apple.SafariTechnologyPreview",
        "com.google.Chrome",
        "com.google.Chrome.beta",
        "com.google.Chrome.dev",
        "com.google.Chrome.canary",
        "org.chromium.Chromium",
        "company.thebrowser.Browser",  // Arc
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
        "com.kagi.kagimacOS",  // Orion
        "net.imput.helium",
        "ai.perplexity.comet",
        "org.chromium.Thorium",
        "ru.yandex.desktop.yandex-browser",
    ]

    /// Starts of bundle IDs that browsers give the web apps they make, beyond
    /// the "<browser ID>.app." form that `isBrowser` checks for every browser.
    /// Each app gets its own ID, so we cannot list them one by one.
    /// Safari's "Add to Dock" apps use this form.
    public static let browserBundleIDPrefixes: [String] = ["com.apple.Safari.WebApp."]

    /// Labels browsers give their address bar. Used only when the page itself
    /// does not report an address, and never when asking the page failed.
    static let addressBarLabels: Set<String> = [
        "Address and search bar",  // Chrome, Edge, Brave and other Chromium browsers
        "Smart Search Field",  // Safari
        "Search or enter address",  // Firefox
    ]

    /// How many elements we look at while searching for the page or the
    /// address bar. The page is usually a few levels below the window.
    public var maxNodes = 2000
    /// How long the search may take. Each element read is a message to the
    /// browser, so a huge page or a frozen browser must not stall capture.
    public var maxDuration: Duration = .milliseconds(200)
    /// Returns the current time. Tests pass a fake clock to test the deadline.
    var now: @Sendable () -> ContinuousClock.Instant = { ContinuousClock.now }

    public init() {}

    /// Bundle IDs ignore case on macOS, so `com.Google.Chrome` counts too.
    /// Web apps made by a browser count as that browser. Chrome, Edge, Brave
    /// and other Chromium browsers name an installed site
    /// "<browser ID>.app.<app ID>".
    public static func isBrowser(bundleID: String) -> Bool {
        let wanted = bundleID.lowercased()
        return browserBundleIDs.contains { browser in
            let lowered = browser.lowercased()
            return wanted == lowered || wanted.hasPrefix(lowered + ".app.")
        }
            || browserBundleIDPrefixes.contains { wanted.hasPrefix($0.lowercased()) }
    }

    /// The address of the page in `window`, or nil if we cannot find one.
    ///
    /// We try three places, from most to least exact: the window's document,
    /// the web area inside it, and the text in the address bar. The web area
    /// and the address bar are found in one walk, which stops at the first
    /// web area with an address, after `maxNodes` elements, or at `maxDuration`.
    ///
    /// The address bar shows what the user is typing, not always the page.
    /// So we use it only when we are sure the page has no address of its own:
    /// every read of the page's address worked and the walk saw the whole
    /// window. When a read failed (for example because the browser did not
    /// answer in time), a node or its children had to be skipped, or the walk
    /// stopped early, we return nil. Then the pipeline drops the snapshot
    /// rather than store a page under the wrong address, which could let a
    /// blocked page through.
    public func url<Node: AccessibilityNode>(in window: Node) -> String? {
        let document = window.documentRead
        if case .value(let text) = document, let address = webAddress(text) {
            return address
        }
        // Set when we cannot be sure the page has no address of its own.
        var unsure = document == .failed
        let deadline = now() + maxDuration
        var queue = [window]
        var next = 0
        var addressBar: Node?
        while next < queue.count && next < maxNodes && now() < deadline {
            let node = queue[next]
            next += 1
            if node.isSecureTextField {
                // Also true when the role could not be read, so this may have
                // been the page itself.
                unsure = true
                continue
            }
            // Read the role once: a second read can fail even when the
            // password check above could read it, and the page would be missed.
            let role = node.role
            if role == nil {
                unsure = true
                continue
            }
            if role == AccessibilityRole.webArea {
                let url = node.urlRead
                if case .value(let text) = url, let address = webAddress(text) {
                    return address
                }
                if url == .failed {
                    // Do not go on to a frame inside the page either: its
                    // address is not the page's.
                    return nil
                }
            }
            if addressBar == nil && isAddressBar(node, role: role) {
                addressBar = node
            }
            guard let children = node.childrenRead else {
                // The page may be among the children we could not read.
                unsure = true
                continue
            }
            queue.append(contentsOf: children)
        }
        // Nodes left in the queue mean the walk hit `maxNodes` or the time
        // limit, and the page may be among them.
        if unsure || next < queue.count {
            return nil
        }
        return addressBar.flatMap(addressBarText)
    }

    private func isAddressBar<Node: AccessibilityNode>(_ node: Node, role: String?) -> Bool {
        role == AccessibilityRole.textField && Self.addressBarLabels.contains(node.label ?? "")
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

    /// Keeps web addresses and drops everything else, such as a window
    /// document that points at a local file.
    private func webAddress(_ candidate: String?) -> String? {
        guard let candidate else {
            return nil
        }
        let isWeb = candidate.hasPrefix("https://") || candidate.hasPrefix("http://")
        return isWeb ? candidate : nil
    }
}
