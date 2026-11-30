import Foundation

public struct ExclusionList: Equatable, Codable, Sendable {
    public var bundleIDs: Set<String>

    public var hosts: [String]

    public var privateWindowMarkers: [String]

    public init(bundleIDs: Set<String>, hosts: [String], privateWindowMarkers: [String]) {
        self.bundleIDs = bundleIDs
        self.hosts = hosts
        self.privateWindowMarkers = privateWindowMarkers
    }

    public static let defaults = ExclusionList(
        bundleIDs: defaultBundleIDs,
        hosts: defaultHosts,
        privateWindowMarkers: defaultPrivateWindowMarkers
    )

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
        return bundleIDs.contains { $0.lowercased() == wanted }
    }

    func isPrivateWindow(title: String) -> Bool {
        privateWindowMarkers.contains { marker in
            title.localizedCaseInsensitiveContains(marker)
        }
    }

    private func blockedHost(for url: String?) -> String? {
        guard let url, let rawHost = URL(string: url)?.host() else {
            return nil
        }
        let host = Self.normalized(rawHost)
        return hosts.first { entry in
            let blockedHost = Self.normalized(entry)
            return host == blockedHost || host.hasSuffix("." + blockedHost)
        }
    }

    private static func normalized(_ host: String) -> String {
        var host = host.lowercased()
        while host.hasSuffix(".") {
            host.removeLast()
        }
        return host
    }
}
