import Foundation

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
        "ai.perplexity.comet",
        "com.openai.atlas",
        "org.chromium.Thorium",
        "net.imput.helium",
        "ru.yandex.desktop.yandex-browser",
        "com.sigmaos.sigmaos.macos",
        "io.ungoogled-software.ungoogled-chromium",
        "com.operasoftware.OperaAir",
        "net.mullvad.mullvadbrowser",
        "io.gitlab.librewolf-community.librewolf",
        "net.librewolf.librewolf",
        "net.waterfox.waterfox",
    ]

    public static let browserBundleIDPrefixes: [String] = ["com.apple.Safari.WebApp."]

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
    var readsGecko = false
    var now: @Sendable () -> ContinuousClock.Instant = { ContinuousClock.now }

    public init() {}

    public static func isBrowser(bundleID: String) -> Bool {
        let wanted = bundleID.lowercased()
        return browserBundleIDs.contains { browser in
            let lowered = browser.lowercased()
            return wanted == lowered || wanted.hasPrefix(lowered + ".app.")
        }
            || browserBundleIDPrefixes.contains { wanted.hasPrefix($0.lowercased()) }
    }

    public func url<Node: AccessibilityNode>(in window: Node) -> String? {
        page(in: window).address
    }

    public func page<Node: AccessibilityNode>(in window: Node) -> BrowserPage {
        walk(in: window).page
    }

    public func walk<Node: AccessibilityNode>(in window: Node) -> PageWalk {
        if !readsGecko, window.isInGecko { return PageWalk(page: .unread, mustStayOut: true) }
        let document = window.documentRead
        if let address = webAddress(document.text) {
            return PageWalk(page: .address(address))
        }
        var walker = PageWalker<Node>(root: window, deadline: now() + maxDuration)
        walker.isUnsure = document == .failed
        let fileDocument = Self.isFile(document.text)
        while let (node, inToolbar) = walker.next(within: maxNodes, now: now) {
            let (role, isSecure, children) = node.readNode()
            if isSecure || role == nil {
                walker.isUnsure = true
                continue
            }
            if role == AccessibilityRole.webArea {
                let url = node.urlRead
                if url == .failed {
                    return PageWalk(page: .unread, foundAddressField: walker.bar != nil)
                }
                if let address = webAddress(url.text) {
                    return PageWalk(
                        page: .address(address),
                        foundAddressField: walker.bar != nil,
                        uncertainAddress: walker.isUnsure || walker.sawAnyPage
                            || document != .missing
                    )
                }
                if Self.isFile(url.text) {
                    return PageWalk(
                        page: .unread,
                        foundAddressField: walker.bar != nil,
                        sawFileURL: true
                    )
                }
                walker.sawPage(isInternal: isInternal(url.text), source: isSource(url.text))
            }
            if walker.isInterface, role == AccessibilityRole.textField {
                if walker.bar == nil && Self.addressBarLabels.contains(node.label ?? "") {
                    walker.bar = node
                } else if inToolbar {
                    walker.toolbarFields.append(node)
                }
            }
            guard let children else {
                walker.isUnsure = true
                continue
            }
            walker.enqueue(children: children, role: role, inToolbar: inToolbar)
        }
        if fileDocument {
            return PageWalk(
                page: .unread,
                foundAddressField: walker.bar != nil,
                hitLimit: !walker.isComplete,
                sawFileURL: true
            )
        }
        return finish(walker)
    }

    private static func isFile(_ text: String?) -> Bool {
        text?.prefix(7).lowercased() == "file://"
    }

    private func finish<Node: AccessibilityNode>(_ walker: PageWalker<Node>) -> PageWalk {
        let complete = walker.isComplete
        let fallback = walker.interfaceDone && walker.toolbarFields.count == 1
        guard let bar = walker.bar ?? (fallback ? walker.toolbarFields.first : nil) else {
            let internalWindow =
                complete && !walker.isUnsure && walker.sawAnyPage && walker.everyPageIsInternal
                && !walker.sawSourcePage
            return PageWalk(page: internalWindow ? .internalPage : .unread, hitLimit: !complete)
        }
        var walk = PageWalk(page: .unread, foundAddressField: true, hitLimit: !complete)
        guard complete, !walker.isUnsure, let text = bar.value else {
            return walk
        }
        walk.readAddressField = true
        let isLabelled = walker.bar != nil
        if let address = addressBarText(text), isLabelled || Self.looksLikeHost(address) {
            walk.page = .address(address)
            return walk
        }
        walk.sawFileURL = Self.isFile(text)
        guard complete, walker.everyPageIsInternal else {
            return walk
        }
        if text.isEmpty || text == bar.placeholder {
            walk.page = .internalPage
            return walk
        }
        walk.page = internalOrSource(text)
        return walk
    }

    static func looksLikeHost(_ address: String) -> Bool {
        URL(string: address)?.host()?.contains(".") ?? false
    }

    private func isSource(_ candidate: String?) -> Bool {
        candidate?.lowercased().hasPrefix(Self.sourceViewPrefix) ?? false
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

    private func isInternal(_ candidate: String?) -> Bool {
        guard let candidate else {
            return false
        }
        return isInternal(candidate)
    }

    private func isInternal(_ text: String) -> Bool {
        guard !text.contains(where: \.isWhitespace), let colon = text.firstIndex(of: ":") else {
            return false
        }
        return Self.internalSchemes.contains(text[..<colon].lowercased())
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
        return webAddress("https://" + text)
    }

    private func webAddress(_ candidate: String?) -> String? {
        guard let candidate else {
            return nil
        }
        let isWeb = candidate.hasPrefix("https://") || candidate.hasPrefix("http://")
        guard isWeb, let host = URL(string: candidate)?.host(), !host.isEmpty,
            host != ".", host != "..", !host.hasPrefix("~"),
            !host.contains(where: { "/\\?#".contains($0) || $0.isWhitespace })
        else { return nil }
        return candidate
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

public struct PageWalk: Equatable, Sendable {
    public var page: BrowserPage
    public var foundAddressField = false
    public var readAddressField = false
    public var hitLimit = false
    var sawFileURL = false
    var uncertainAddress = false
    var mustStayOut = false

    var keptPage: BrowserPage? { mustStayOut ? nil : page }
}

struct PageWalker<Node: AccessibilityNode> {
    private var interface: [(Node, Bool)]
    private var content: [Node] = []
    private var nextInterface = 0
    private var nextContent = 0
    private var visited = 0
    private let deadline: ContinuousClock.Instant
    private(set) var isInterface = true
    var bar: Node?
    var toolbarFields: [Node] = []
    var isUnsure = false
    private(set) var sawAnyPage = false
    private(set) var everyPageIsInternal = true
    private(set) var sawSourcePage = false

    init(root: Node, deadline: ContinuousClock.Instant) {
        interface = [(root, false)]
        self.deadline = deadline
    }

    var interfaceDone: Bool { nextInterface == interface.count }

    var isComplete: Bool { interfaceDone && nextContent == content.count }

    mutating func next(
        within maxNodes: Int,
        now: () -> ContinuousClock.Instant
    ) -> (Node, Bool)? {
        guard visited < maxNodes, now() < deadline else { return nil }
        if nextInterface < interface.count {
            visited += 1
            nextInterface += 1
            isInterface = true
            return interface[nextInterface - 1]
        }
        guard nextContent < content.count else { return nil }
        visited += 1
        nextContent += 1
        isInterface = false
        return (content[nextContent - 1], false)
    }

    mutating func sawPage(isInternal: Bool, source: Bool) {
        sawAnyPage = true
        everyPageIsInternal = everyPageIsInternal && (isInternal || source)
        sawSourcePage = sawSourcePage || source
    }

    mutating func enqueue(children: [Node], role: String?, inToolbar: Bool) {
        guard isInterface, role != AccessibilityRole.webArea else {
            content.append(contentsOf: children)
            return
        }
        let toolbar = inToolbar || role == AccessibilityRole.toolbar
        interface.append(contentsOf: children.map { ($0, toolbar) })
    }
}
