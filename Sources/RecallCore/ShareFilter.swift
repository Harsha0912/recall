import Foundation

public struct ShareFilter: Equatable, Codable, Sendable {
    public var bundleIDs: [String]
    public var hosts: [String]

    public init(bundleIDs: [String] = [], hosts: [String] = []) {
        self.bundleIDs = bundleIDs
        self.hosts = hosts
    }

    public var isEmpty: Bool {
        bundleIDs.isEmpty && hosts.isEmpty
    }

    public func hides(bundleID: String, url: String?) -> Bool {
        hidesApp(bundleID) || hidesSite(url)
    }

    private func hidesApp(_ bundleID: String) -> Bool {
        let wanted = bundleID.lowercased()
        return bundleIDs.contains { hidden in
            let lowered = hidden.lowercased()
            guard !lowered.isEmpty else { return false }
            return wanted == lowered || wanted.hasPrefix(lowered + ".app.")
                || wanted.hasPrefix(lowered + ".webapp.")
        }
    }

    private func hidesSite(_ url: String?) -> Bool {
        guard !hosts.isEmpty else { return false }
        let sites = ExclusionList(bundleIDs: [], hosts: hosts, privateWindowMarkers: [])
        return sites.blockedHost(for: url) != nil
    }
}
