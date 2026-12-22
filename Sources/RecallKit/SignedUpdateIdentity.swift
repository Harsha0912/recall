import Foundation
import Security

package enum SignedUpdateIdentity {
    package enum Status: Equatable, Sendable {
        case eligible(team: String)
        case notDeveloperID
        case unverified
    }

    static let developerID =
        "anchor apple generic and certificate 1[field.1.2.840.113635.100.6.2.6] exists and certificate leaf[field.1.2.840.113635.100.6.1.13] exists"

    package static func check(bundle: URL) -> Status {
        check(
            bundle: bundle,
            inspect: { try UpdateIdentity().inspect(bundle: $0) },
            developerID: satisfiesDeveloperID
        )
    }

    static func check(
        bundle: URL,
        inspect: (URL) throws -> UpdateBuild,
        developerID: (URL) -> Bool
    ) -> Status {
        guard let build = try? inspect(bundle) else { return .unverified }
        guard developerID(bundle) else { return .notDeveloperID }
        return .eligible(team: build.team)
    }

    package static let isRelease: Bool = {
        var code: SecCode?
        var requirement: SecRequirement?
        guard SecCodeCopySelf([], &code) == errSecSuccess, let code,
            SecRequirementCreateWithString(developerID as CFString, [], &requirement)
                == errSecSuccess, let requirement
        else { return false }
        return SecCodeCheckValidity(code, [], requirement) == errSecSuccess
    }()

    package static func satisfiesDeveloperID(_ bundle: URL) -> Bool {
        var code: SecStaticCode?
        var requirement: SecRequirement?
        let flags = SecCSFlags(
            rawValue: kSecCSCheckAllArchitectures | kSecCSCheckNestedCode
                | kSecCSStrictValidate | SecCSFlags.noNetworkAccess.rawValue
        )
        guard SecStaticCodeCreateWithPath(bundle as CFURL, [], &code) == errSecSuccess, let code,
            SecRequirementCreateWithString(developerID as CFString, [], &requirement)
                == errSecSuccess, let requirement
        else { return false }
        return SecStaticCodeCheckValidity(code, flags, requirement) == errSecSuccess
    }
}
