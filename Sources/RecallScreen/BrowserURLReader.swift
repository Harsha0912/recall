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
        "com.google.Chrome.canary",
        "org.chromium.Chromium",
        "company.thebrowser.Browser",  // Arc
        "company.thebrowser.dia",
        "com.microsoft.edgemac",
        "com.brave.Browser",
        "com.vivaldi.Vivaldi",
        "com.operasoftware.Opera",
        "org.mozilla.firefox",
        "app.zen-browser.zen",
        "com.kagi.kagimacOS",  // Orion
    ]

    /// Labels browsers give their address bar. Used only when the page itself
    /// does not report an address.
    static let addressBarLabels: Set<String> = [
        "Address and search bar",  // Chrome, Edge, Brave and other Chromium browsers
        "Smart Search Field",  // Safari
        "Search or enter address",  // Firefox
    ]

    /// How many elements we look at while searching for the page or the
    /// address bar. The page is usually a few levels below the window.
    var maxNodes = 2000

    public init() {}

    public static func isBrowser(bundleID: String) -> Bool {
        browserBundleIDs.contains(bundleID)
    }

    /// The address of the page in `window`, or nil if we cannot find one.
    ///
    /// We try three places, from most to least exact: the window's document,
    /// the web area inside it, and the text in the address bar.
    public func url<Node: AccessibilityNode>(in window: Node) -> String? {
        if let address = webAddress(window.document) {
            return address
        }
        let webArea = window.firstNode(maxNodes: maxNodes) { node in
            node.role == AccessibilityRole.webArea && webAddress(node.url) != nil
        }
        if let address = webAddress(webArea?.url) {
            return address
        }
        return addressBarText(in: window)
    }

    private func addressBarText<Node: AccessibilityNode>(in window: Node) -> String? {
        let addressBar = window.firstNode(maxNodes: maxNodes) { node in
            node.role == AccessibilityRole.textField
                && Self.addressBarLabels.contains(node.label ?? "")
        }
        guard let text = addressBar?.value, !text.isEmpty, !text.contains(" ") else {
            return nil
        }
        // Browsers often hide the scheme in the address bar ("github.com/...").
        return text.contains("://") ? text : "https://" + text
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
