public struct BrowserURLReader: Sendable {
    public static let browserBundleIDs: Set<String> = [
        "com.apple.Safari",
        "com.apple.SafariTechnologyPreview",
        "com.google.Chrome",
        "com.google.Chrome.canary",
        "org.chromium.Chromium",
        "company.thebrowser.Browser",
        "company.thebrowser.dia",
        "com.microsoft.edgemac",
        "com.brave.Browser",
        "com.vivaldi.Vivaldi",
        "com.operasoftware.Opera",
        "org.mozilla.firefox",
        "app.zen-browser.zen",
        "com.kagi.kagimacOS",
    ]

    static let addressBarLabels: Set<String> = [
        "Address and search bar",
        "Smart Search Field",
        "Search or enter address",
    ]

    public var maxNodes = 2000
    public var maxDuration: Duration = .milliseconds(200)
    var now: @Sendable () -> ContinuousClock.Instant = { ContinuousClock.now }

    public init() {}

    public static func isBrowser(bundleID: String) -> Bool {
        let wanted = bundleID.lowercased()
        return browserBundleIDs.contains { $0.lowercased() == wanted }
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
            let role = node.role
            if node.isSecureTextField(role: role) {
                continue
            }
            if role == AccessibilityRole.webArea, let address = webAddress(node.url) {
                return address
            }
            if addressBar == nil && isAddressBar(node, role: role) {
                addressBar = node
            }
            queue.append(contentsOf: node.children)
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
        return text.contains("://") ? text : "https://" + text
    }

    private func webAddress(_ candidate: String?) -> String? {
        guard let candidate else {
            return nil
        }
        let isWeb = candidate.hasPrefix("https://") || candidate.hasPrefix("http://")
        return isWeb ? candidate : nil
    }
}
