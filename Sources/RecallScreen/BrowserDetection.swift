import AppKit
import Foundation

public enum AppKind: Equatable, Sendable {
    case browser
    case embedsChromium
    case other
}

public enum BundleEngine: Equatable, Sendable {
    case chromiumBrowser
    case geckoBrowser
    case webHandler
    case embeddedChromium
    case other

    var kind: AppKind {
        switch self {
        case .chromiumBrowser, .geckoBrowser, .webHandler: .browser
        case .embeddedChromium: .embedsChromium
        case .other: .other
        }
    }
}

public final class BrowserDetection: @unchecked Sendable {
    public static let shared = BrowserDetection()

    static let notBrowsers: Set<String> = ["org.mozilla.thunderbird"]

    private let lock = NSLock()
    private var engines: [String: BundleEngine] = [:]
    private var processKinds: [String: AppKind] = [:]
    private let inspect: @Sendable (URL) -> BundleEngine
    private let locate: @Sendable (Int32) -> URL?

    public init(
        inspect: @escaping @Sendable (URL) -> BundleEngine = BundleInspection.engine(ofBundleAt:),
        locate: @escaping @Sendable (Int32) -> URL? = {
            NSRunningApplication(processIdentifier: $0)?.bundleURL
        }
    ) {
        self.inspect = inspect
        self.locate = locate
    }

    public static func isListed(bundleID: String) -> Bool {
        BrowserURLReader.isBrowser(bundleID: bundleID)
            || ScreenPrivacy.isAlwaysPrivate(bundleID: bundleID)
    }

    public func kind(bundleID: String, bundleURL: URL?) -> AppKind {
        if Self.isListed(bundleID: bundleID) { return .browser }
        let kind = engine(bundleID: bundleID, bundleURL: bundleURL).kind
        if kind == .browser, Self.notBrowsers.contains(bundleID.lowercased()) {
            return .other
        }
        return kind
    }

    public func kind(processID: Int32, bundleID: String) -> AppKind {
        if Self.isListed(bundleID: bundleID) { return .browser }
        let key = "\(processID)\n\(bundleID)"
        if let known = lock.withLock({ processKinds[key] }) { return known }
        guard let url = locate(processID) else { return kind(bundleID: bundleID, bundleURL: nil) }
        let found = kind(bundleID: bundleID, bundleURL: url)
        lock.withLock { processKinds[key] = found }
        return found
    }

    public func isBrowser(bundleID: String, bundleURL: URL?) -> Bool {
        kind(bundleID: bundleID, bundleURL: bundleURL) == .browser
    }

    func engine(bundleID: String, bundleURL: URL?) -> BundleEngine {
        guard let bundleURL else { return .other }
        let key = [
            bundleID.lowercased(), bundleURL.standardizedFileURL.path, Self.stamp(of: bundleURL),
        ]
        .joined(separator: "\n")
        if let known = lock.withLock({ engines[key] }) { return known }
        let found = inspect(bundleURL)
        lock.withLock { engines[key] = found }
        return found
    }
}

extension BrowserDetection {
    static func stamp(of bundleURL: URL) -> String {
        let plist = bundleURL.appending(path: "Contents/Info.plist")
        let changed = try? plist.resourceValues(forKeys: [.contentModificationDateKey])
            .contentModificationDate
        return changed.map { String($0.timeIntervalSinceReferenceDate) } ?? ""
    }
}

public enum BundleInspection {
    static let chromiumMarker = "chrome_100_percent.pak"
    static let electronFramework = "Electron Framework.framework"
    static let embeddedFramework = "Chromium Embedded Framework.framework"
    static let webSchemes: Set<String> = ["http", "https"]

    @Sendable public static func engine(ofBundleAt url: URL) -> BundleEngine {
        let contents = url.appending(path: "Contents", directoryHint: .isDirectory)
        let frameworks = contents.appending(path: "Frameworks", directoryHint: .isDirectory)
        let resources = contents.appending(path: "Resources", directoryHint: .isDirectory)
        let files = FileManager.default
        let names = (try? files.contentsOfDirectory(atPath: frameworks.path)) ?? []
        if names.contains(electronFramework) || names.contains(embeddedFramework)
            || files.fileExists(atPath: resources.appending(path: "app.asar").path)
            || files.fileExists(atPath: resources.appending(path: "app").path)
        {
            return .embeddedChromium
        }
        if files.fileExists(atPath: contents.appending(path: "MacOS/XUL").path)
            || names.contains("XUL.framework")
        {
            return .geckoBrowser
        }
        let chromium = names.filter { $0.hasSuffix(".framework") }.contains { name in
            let framework = frameworks.appending(path: name, directoryHint: .isDirectory)
            return ["Resources", "Versions/Current/Resources"].contains { folder in
                files.fileExists(
                    atPath: framework.appending(path: folder).appending(path: chromiumMarker).path
                )
            }
        }
        if chromium { return .chromiumBrowser }
        return handlesWebAddresses(contents: contents) ? .webHandler : .other
    }

    static func handlesWebAddresses(contents: URL) -> Bool {
        guard let data = try? Data(contentsOf: contents.appending(path: "Info.plist")),
            let plist = try? PropertyListSerialization.propertyList(from: data, format: nil)
                as? [String: Any],
            let types = plist["CFBundleURLTypes"] as? [[String: Any]]
        else { return false }
        return types.contains { type in
            let schemes = type["CFBundleURLSchemes"] as? [String] ?? []
            return schemes.contains { webSchemes.contains($0.lowercased()) }
        }
    }
}
