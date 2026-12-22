import Darwin
import Foundation
import RecallCore
import Security

struct WindowServerProcess: Sendable {
    static let bundleID = "com.apple.WindowServer"
    static let paths: Set<String> = [
        "/System/Library/PrivateFrameworks/SkyLight.framework/Resources/WindowServer",
        "/System/Library/PrivateFrameworks/SkyLight.framework/Versions/A/Resources/WindowServer",
    ]
    static let userID: UInt32 = 88
    static let launchdProcessID: UInt32 = 1

    struct Owner: Equatable, Sendable {
        var userID: UInt32
        var parentProcessID: UInt32
    }

    var path: @Sendable (Int32) -> String? = { Self.path(of: $0) }
    var owner: @Sendable (Int32) -> Owner? = { Self.owner(of: $0) }
    var isSignedByApple: @Sendable (Int32) -> Bool = { Self.isSignedByApple($0) }

    func isWindowServer(_ processID: Int32) -> Bool {
        guard processID > 0, let path = path(processID), Self.paths.contains(path),
            owner(processID)
                == Owner(userID: Self.userID, parentProcessID: Self.launchdProcessID)
        else { return false }
        return isSignedByApple(processID)
    }

    func naming(
        _ apps: [ScreenApp],
        shown: Set<Int32>,
        exclusions: ExclusionList
    ) -> [ScreenApp] {
        guard
            !CaptureFilterPlan.belongs(
                bundleID: Self.bundleID,
                toAnyOf: exclusions.effectiveBundleIDs.map { $0.lowercased() }
            )
        else { return apps }
        return apps.map { app in
            guard app.bundleID.isEmpty, shown.contains(app.processID),
                isWindowServer(app.processID)
            else { return app }
            var named = app
            named.bundleID = Self.bundleID
            return named
        }
    }

    private static func path(of processID: Int32) -> String? {
        var buffer = [UInt8](repeating: 0, count: 4 * Int(MAXPATHLEN))
        let length = proc_pidpath(processID, &buffer, UInt32(buffer.count))
        guard length > 0 else { return nil }
        return String(bytes: buffer.prefix(Int(length)), encoding: .utf8)
    }

    private static func owner(of processID: Int32) -> Owner? {
        var info = proc_bsdshortinfo()
        let size = Int32(MemoryLayout<proc_bsdshortinfo>.size)
        guard proc_pidinfo(processID, PROC_PIDT_SHORTBSDINFO, 0, &info, size) == size else {
            return nil
        }
        return Owner(userID: info.pbsi_uid, parentProcessID: info.pbsi_ppid)
    }

    private static func isSignedByApple(_ processID: Int32) -> Bool {
        var code: SecCode?
        var requirement: SecRequirement?
        let attributes = [kSecGuestAttributePid: processID] as CFDictionary
        let rule = "anchor apple and identifier \"\(bundleID)\"" as CFString
        guard SecCodeCopyGuestWithAttributes(nil, attributes, [], &code) == errSecSuccess,
            SecRequirementCreateWithString(rule, [], &requirement) == errSecSuccess,
            let code, let requirement
        else { return false }
        return SecCodeCheckValidity(code, [], requirement) == errSecSuccess
    }
}
