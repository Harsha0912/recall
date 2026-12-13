import CoreFoundation
import Foundation
import RecallCore
import RecallStorage

package struct AppBuildStamp: Equatable, Sendable {
    package let revision: String
    package let verificationOnly: Bool

    package init?(info: [String: Any]) {
        guard info["CFBundleShortVersionString"] as? String == RecallVersion.current,
            info["CFBundleVersion"] as? String == RecallVersion.current
        else { return nil }
        if let marker = info[VerificationLaunch.marker] {
            guard let flag = marker as? NSNumber,
                CFGetTypeID(flag) == CFBooleanGetTypeID(), flag.boolValue,
                info["RecallRevision"] == nil, info["RecallSchemaVersion"] == nil,
                info["RecallGoogleClientID"] == nil, info["RecallGoogleClientSecret"] == nil,
                let revision = info["RecallVerificationRevision"] as? String
            else { return nil }
            self.init(revision: nil, verificationRevision: revision)
        } else {
            guard info["RecallVerificationRevision"] == nil,
                let schema = info["RecallSchemaVersion"] as? NSNumber,
                CFGetTypeID(schema) != CFBooleanGetTypeID(),
                ["c", "s", "i", "l", "q"].contains(String(cString: schema.objCType)),
                schema.int64Value == Int64(Schema.latestVersion),
                let revision = info["RecallRevision"] as? String
            else { return nil }
            self.init(revision: revision, verificationRevision: nil)
        }
    }

    init?(revision: String?, verificationRevision: String?) {
        guard (revision == nil) != (verificationRevision == nil),
            let value = revision ?? verificationRevision,
            value.utf8.count == 40, value.wholeMatch(of: /[0-9a-f]{40}/) != nil
        else { return nil }
        self.revision = value
        verificationOnly = verificationRevision != nil
    }

    package var suffix: String {
        let short = revision.prefix(8)
        return verificationOnly ? " (verification only, \(short))" : " (\(short))"
    }
}
