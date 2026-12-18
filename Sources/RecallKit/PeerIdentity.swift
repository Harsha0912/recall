import Darwin
import Foundation
import Security

package struct PeerIdentity: Hashable, Sendable {
    package let team: String
    package let identifier: String
}

package struct PeerProcess: Hashable, Sendable {
    package let pid: Int32
    package let version: Int32

    package var unique: UInt64 {
        UInt64(UInt32(bitPattern: pid)) << 32 | UInt64(UInt32(bitPattern: version))
    }

    init(_ token: audit_token_t) {
        pid = Int32(bitPattern: token.val.5)
        version = Int32(bitPattern: token.val.7)
    }
}

package enum PeerLauncher: Hashable, Sendable {
    case signed(PeerIdentity, PeerProcess)
    case unidentified
}

package enum PeerFailure: Error, Equatable, Sendable {
    case unsigned, unsafeFolder, pathTooLong, busy, unavailable, refused
    case system(Int32)
}

package struct PeerPolicy: Sendable {
    let requirement: String
    let hardened: Bool
    package let identity: PeerIdentity?

    package init(requirement: String, hardened: Bool, identity: PeerIdentity?) {
        self.requirement = requirement
        self.hardened = hardened
        self.identity = identity
    }

    package static func recall() throws -> PeerPolicy {
        guard let own = PeerSignature.own(), own.signature.hardened, let team = own.signature.team
        else { throw PeerFailure.unsigned }
        return PeerPolicy(
            requirement: own.requirement,
            hardened: true,
            identity: PeerIdentity(team: team, identifier: own.signature.identifier)
        )
    }

    package static func ownRequirement() throws -> String {
        guard let own = PeerSignature.own() else { throw PeerFailure.unsigned }
        return own.requirement
    }

    func admit(_ token: audit_token_t) -> PeerIdentity? {
        guard token.val.1 == geteuid(),
            let signature = PeerSignature(token: token, requirement: requirement)
        else { return nil }
        if hardened {
            guard signature.hardened, let team = signature.team else { return nil }
            return PeerIdentity(team: team, identifier: signature.identifier)
        }
        return PeerIdentity(team: signature.team ?? "", identifier: signature.identifier)
    }
}

struct PeerSignature {
    static let weakening = [
        "com.apple.security.get-task-allow",
        "com.apple.security.cs.allow-dyld-environment-variables",
        "com.apple.security.cs.disable-library-validation",
    ]

    let identifier: String
    let team: String?
    let hardened: Bool

    init?(fields: [String: Any]) {
        guard let identifier = fields[kSecCodeInfoIdentifier as String] as? String,
            !identifier.isEmpty
        else { return nil }
        let team = fields[kSecCodeInfoTeamIdentifier as String] as? String
        let flags = (fields[kSecCodeInfoFlags as String] as? NSNumber)?.uint32Value ?? 0
        let entitlements = fields[kSecCodeInfoEntitlementsDict as String] as? [String: Any] ?? [:]
        self.identifier = identifier
        self.team = team?.isEmpty == false ? team : nil
        hardened =
            self.team != nil && flags & SecCodeSignatureFlags.runtime.rawValue != 0
            && !Self.weakening.contains { entitlements[$0] as? Bool == true }
    }

    init?(token: audit_token_t, requirement: String?) {
        var token = token
        let audit = Data(bytes: &token, count: MemoryLayout<audit_token_t>.size)
        var code: SecCode?
        var parsed: SecRequirement?
        if let requirement {
            guard
                SecRequirementCreateWithString(requirement as CFString, [], &parsed)
                    == errSecSuccess
            else { return nil }
        }
        guard
            SecCodeCopyGuestWithAttributes(
                nil,
                [kSecGuestAttributeAudit: audit] as CFDictionary,
                [],
                &code
            ) == errSecSuccess, let code,
            SecCodeCheckValidity(code, [], parsed) == errSecSuccess,
            let fields = Self.fields(of: code)
        else { return nil }
        self.init(fields: fields)
    }

    static func own() -> (signature: PeerSignature, requirement: String)? {
        var code: SecCode?
        var staticCode: SecStaticCode?
        var requirement: SecRequirement?
        var text: CFString?
        guard SecCodeCopySelf([], &code) == errSecSuccess, let code,
            SecCodeCopyStaticCode(code, [], &staticCode) == errSecSuccess, let staticCode,
            SecCodeCopyDesignatedRequirement(staticCode, [], &requirement) == errSecSuccess,
            let requirement,
            SecRequirementCopyString(requirement, [], &text) == errSecSuccess, let text,
            let fields = fields(of: code), let signature = PeerSignature(fields: fields)
        else { return nil }
        return (signature, text as String)
    }

    private static func fields(of code: SecCode) -> [String: Any]? {
        var staticCode: SecStaticCode?
        var info: CFDictionary?
        guard SecCodeCopyStaticCode(code, [], &staticCode) == errSecSuccess, let staticCode,
            SecCodeCopySigningInformation(
                staticCode,
                SecCSFlags(rawValue: kSecCSSigningInformation | kSecCSRequirementInformation),
                &info
            ) == errSecSuccess
        else { return nil }
        return info as? [String: Any]
    }
}

struct PeerLineage: Sendable {
    var start: @Sendable (Int32) -> PeerStart?
    var token: @Sendable (Int32) -> audit_token_t?
    var signature: @Sendable (audit_token_t) -> PeerSignature?

    static let live = PeerLineage(
        start: { PeerStart(pid: $0) },
        token: { PeerLauncher.auditToken(pid: $0) },
        signature: { PeerSignature(token: $0, requirement: nil) }
    )
}

extension PeerLauncher {
    static func parent(of relay: PeerProcess, reading lineage: PeerLineage = .live) -> PeerLauncher
    {
        guard let child = lineage.start(relay.pid), child.parent > 1,
            let first = lineage.start(child.parent), first.started <= child.started,
            let token = lineage.token(child.parent),
            Int32(bitPattern: token.val.5) == child.parent,
            let signature = lineage.signature(token), signature.hardened,
            let team = signature.team,
            lineage.start(child.parent)?.started == first.started,
            lineage.start(relay.pid) == child
        else { return .unidentified }
        return .signed(
            PeerIdentity(team: team, identifier: signature.identifier),
            PeerProcess(token)
        )
    }

    static func auditToken(pid: Int32) -> audit_token_t? {
        var port = mach_port_name_t()
        guard task_name_for_pid(mach_task_self_, pid, &port) == KERN_SUCCESS else { return nil }
        defer { mach_port_deallocate(mach_task_self_, port) }
        var token = audit_token_t()
        var count = mach_msg_type_number_t(
            MemoryLayout<audit_token_t>.size / MemoryLayout<natural_t>.size
        )
        let status = withUnsafeMutablePointer(to: &token) { pointer in
            pointer.withMemoryRebound(to: integer_t.self, capacity: Int(count)) {
                task_info(port, task_flavor_t(TASK_AUDIT_TOKEN), $0, &count)
            }
        }
        return status == KERN_SUCCESS ? token : nil
    }
}

struct PeerStart: Equatable {
    let parent: Int32
    let started: UInt64

    init(parent: Int32, started: UInt64) {
        self.parent = parent
        self.started = started
    }

    init?(pid: Int32) {
        var info = proc_bsdinfo()
        let size = Int32(MemoryLayout<proc_bsdinfo>.size)
        guard pid > 0, proc_pidinfo(pid, PROC_PIDTBSDINFO, 0, &info, size) == size else {
            return nil
        }
        parent = Int32(bitPattern: info.pbi_ppid)
        started = info.pbi_start_tvsec * 1_000_000 + info.pbi_start_tvusec
    }
}
