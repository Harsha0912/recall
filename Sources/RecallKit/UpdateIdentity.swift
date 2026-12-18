import CryptoKit
import Darwin
import Foundation
import MachO
import Security
#if DEBUG
    import RecallStorage
#endif

struct UpdateIdentity {
    enum Failure: Error {
        case invalidBundle, unsupportedArchitecture, invalidSignature, identityMismatch
    }

    struct Signature: Encodable {
        let identifier: String
        let team: String
        let requirement: Data
        let entitlements: Data?
        var flags = SecCodeSignatureFlags()

        private enum CodingKeys: String, CodingKey {
            case identifier, team, requirement, entitlements
        }
    }

    private struct Permissions: Encodable {
        let app: Signature
        let cli: Signature
        let framework: Signature
        let purposes: [String: String]
        let localizations: [String: String]
    }

    private struct Verified {
        let build: UpdateBuild
        let drive: String?
        let digestWorker: String?
        let channel: UpdateChannel?
    }

    private struct Snapshot: Equatable {
        var files: [String: String] = [:]
        var plist = Data()
    }

    private static let worker = "Contents/MacOS/recall-digest-worker"
    private static let frameworks = [
        "SQLCipher": "net.zetetic.SQLCipher", "llama": "org.ggml.llama",
    ]
    private static let sparkle = "Contents/Frameworks/Sparkle.framework"
    private static let sparkleCode = [
        "": "org.sparkle-project.Sparkle",
        "/Versions/B/Autoupdate": "org.sparkle-project.Sparkle.Autoupdate",
        "/Versions/B/Updater.app": "org.sparkle-project.Sparkle.Updater",
    ]
    private static let sparkleLinks = [
        "Sparkle", "Autoupdate", "Updater.app", "Resources", "Headers", "Modules", "PrivateHeaders",
    ]
    private static let sparkleRequired = [
        "Versions/Current", "Sparkle", "Autoupdate", "Updater.app", "Resources",
        "Versions/B/Sparkle", "Versions/B/Autoupdate", "Versions/B/Resources/Info.plist",
        "Versions/B/Updater.app/Contents/MacOS/Updater",
        "Versions/B/Updater.app/Contents/Info.plist",
    ]

    private let check: (URL) throws -> Signature

    init(check: @escaping (URL) throws -> Signature = UpdateIdentity.signature(at:)) {
        self.check = check
    }

    #if DEBUG
        private var isVerificationFixture = false

        static func verificationFixtures(
            check: @escaping (URL) throws -> Signature = UpdateIdentity.signature(at:)
        ) -> UpdateIdentity {
            var identity = UpdateIdentity(check: check)
            identity.isVerificationFixture = true
            return identity
        }
    #endif

    func verify(bundle: URL, approved: UpdateBuild) throws -> UpdateBuild {
        let observed = try inspect(bundle: bundle)
        guard observed == approved else { throw Failure.identityMismatch }
        return observed
    }

    func inspect(bundle: URL) throws -> UpdateBuild {
        try read(bundle).build
    }

    func verifyUpgrade(
        installed: URL,
        candidate: URL,
        approval: UpdateCheck.Approval,
        review: (payload: UpdateAssessment.Review, key: Data)? = nil,
        requireEnrollment: Bool = false,
        beforeFinalDigest: () throws -> Void = {}
    ) throws {
        let prior = try read(installed)
        let next = try read(candidate)
        guard prior.build == approval.installed, next.build == approval.candidate,
            prior.build.team == next.build.team, prior.build.bundleID == next.build.bundleID,
            prior.build.permissionIdentity == next.build.permissionIdentity,
            prior.build.schema == next.build.schema,
            !requireEnrollment || prior.channel != nil,
            prior.channel?.permits(next.channel, review: review) ?? (next.channel == nil),
            prior.drive == nil || prior.drive == next.drive,
            prior.digestWorker == nil || prior.digestWorker == next.digestWorker
        else { throw Failure.identityMismatch }
        try beforeFinalDigest()
        guard try Self.digest(Self.snapshot(installed).files) == approval.installed.digest,
            try Self.digest(Self.snapshot(candidate).files) == approval.candidate.digest
        else { throw Failure.identityMismatch }
    }

    private func stamp(_ info: [String: Any]) throws -> (String, Int) {
        #if DEBUG
            if isVerificationFixture {
                guard let marker = info[VerificationLaunch.marker] as? NSNumber,
                    CFGetTypeID(marker) == CFBooleanGetTypeID(), marker.boolValue,
                    info["RecallRevision"] == nil, info["RecallSchemaVersion"] == nil,
                    info["RecallGoogleClientID"] == nil, info["RecallGoogleClientSecret"] == nil,
                    let revision = info["RecallVerificationRevision"] as? String
                else { throw Failure.invalidBundle }
                return (revision, Schema.latestVersion)
            }
        #endif
        guard info[VerificationLaunch.marker] == nil, info["RecallVerificationRevision"] == nil,
            let revision = info["RecallRevision"] as? String,
            let schema = info["RecallSchemaVersion"] as? NSNumber,
            CFGetTypeID(schema) != CFBooleanGetTypeID(), let number = Int(schema.stringValue)
        else { throw Failure.invalidBundle }
        return (revision, number)
    }

    private func read(_ bundle: URL) throws -> Verified {
        let snapshot = try Self.snapshot(bundle)
        guard
            let info = try PropertyListSerialization.propertyList(
                from: snapshot.plist,
                options: [],
                format: nil
            ) as? [String: Any],
            info["CFBundleExecutable"] as? String == "RecallApp",
            info["CFBundlePackageType"] as? String == "APPL",
            let identifier = info["CFBundleIdentifier"] as? String,
            let version = info["CFBundleShortVersionString"] as? String,
            info["CFBundleVersion"] as? String == version
        else { throw Failure.invalidBundle }
        let (revision, number) = try stamp(info)
        guard revision.utf8.count == 40, revision.allSatisfy({ "0123456789abcdef".contains($0) })
        else { throw Failure.invalidBundle }

        var purposes: [String: String] = [:]
        for (key, value) in info where key.contains("UsageDescription") {
            guard let text = value as? String,
                !text.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
            else { throw Failure.invalidBundle }
            purposes[key] = text
        }
        guard purposes["NSMicrophoneUsageDescription"] != nil else { throw Failure.invalidBundle }

        var drive: String?
        if info["RecallGoogleClientID"] != nil || info["RecallGoogleClientSecret"] != nil {
            guard let client = info["RecallGoogleClientID"] as? String,
                let secret = info["RecallGoogleClientSecret"] as? String,
                !client.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty,
                !secret.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
            else { throw Failure.invalidBundle }
            drive = try Self.digest([client, secret])
        }

        let app = try check(bundle)
        let cli = try check(bundle.appendingPathComponent("Contents/MacOS/recall"))
        let framework = try check(
            bundle.appendingPathComponent("Contents/Frameworks/SQLCipher.framework")
        )
        guard app.identifier == identifier, cli.identifier == identifier,
            app.team == cli.team, app.team == framework.team,
            framework.identifier == Self.frameworks["SQLCipher"], framework.entitlements == nil,
            app.entitlements?.isEmpty == false, cli.entitlements?.isEmpty == false,
            !app.requirement.isEmpty, !cli.requirement.isEmpty, !framework.requirement.isEmpty
        else { throw Failure.identityMismatch }

        var digestWorker: String?
        if snapshot.files[Self.worker] != nil {
            let worker = try check(bundle.appendingPathComponent(Self.worker))
            let llama = try check(
                bundle.appendingPathComponent("Contents/Frameworks/llama.framework")
            )
            guard worker.identifier == identifier + ".digest-worker", worker.team == app.team,
                llama.identifier == Self.frameworks["llama"], llama.team == app.team,
                worker.entitlements == nil, llama.entitlements == nil,
                !worker.requirement.isEmpty, !llama.requirement.isEmpty
            else { throw Failure.identityMismatch }
            digestWorker = try Self.digest([worker, llama])
        }
        if snapshot.files[Self.sparkle + "/Versions/Current"] != nil {
            for (path, expected) in Self.sparkleCode {
                let part = try check(bundle.appendingPathComponent(Self.sparkle + path))
                guard part.identifier == expected, part.team == app.team,
                    part.entitlements == nil, part.flags.contains(.runtime),
                    !part.requirement.isEmpty
                else { throw Failure.identityMismatch }
            }
        }
        guard try Self.snapshot(bundle) == snapshot else { throw Failure.identityMismatch }

        let permissions = Permissions(
            app: app,
            cli: cli,
            framework: framework,
            purposes: purposes,
            localizations: snapshot.files.filter { $0.key.hasSuffix("/InfoPlist.strings") }
        )
        let build = UpdateBuild(
            version: version,
            revision: revision,
            digest: try Self.digest(snapshot.files),
            bundleID: identifier,
            team: app.team,
            permissionIdentity: try Self.digest(permissions),
            schema: number
        )
        guard build.complete else { throw Failure.invalidBundle }
        return Verified(
            build: build,
            drive: drive,
            digestWorker: digestWorker,
            channel: try UpdateChannel(info: info)
        )
    }

    static func signature(at url: URL) throws -> Signature {
        var code: SecStaticCode?
        var anchor: SecRequirement?
        var requirement: SecRequirement?
        var bytes: CFData?
        var details: CFDictionary?
        let flags = SecCSFlags(
            rawValue: kSecCSCheckAllArchitectures | kSecCSCheckNestedCode
                | kSecCSStrictValidate | SecCSFlags.noNetworkAccess.rawValue
        )
        guard SecStaticCodeCreateWithPath(url as CFURL, [], &code) == errSecSuccess, let code,
            SecRequirementCreateWithString("anchor apple generic" as CFString, [], &anchor)
                == errSecSuccess, let anchor,
            SecStaticCodeCheckValidity(code, flags, anchor) == errSecSuccess,
            SecCodeCopyDesignatedRequirement(code, [], &requirement) == errSecSuccess,
            let requirement,
            SecRequirementCopyData(requirement, [], &bytes) == errSecSuccess, let bytes,
            SecCodeCopySigningInformation(
                code,
                SecCSFlags(rawValue: kSecCSSigningInformation),
                &details
            )
                == errSecSuccess,
            let info = details as? [String: Any],
            let team = info[kSecCodeInfoTeamIdentifier as String] as? String,
            let identifier = info[kSecCodeInfoIdentifier as String] as? String
        else { throw Failure.invalidSignature }
        return Signature(
            identifier: identifier,
            team: team,
            requirement: bytes as Data,
            entitlements: info[kSecCodeInfoEntitlements as String] as? Data,
            flags: SecCodeSignatureFlags(
                rawValue: (info[kSecCodeInfoFlags as String] as? NSNumber)?.uint32Value ?? 0
            )
        )
    }

    private static func digest(_ value: some Encodable) throws -> String {
        let encoder = JSONEncoder()
        encoder.outputFormatting = .sortedKeys
        return hex(SHA256.hash(data: try encoder.encode(value)))
    }

    private static func hex(_ hash: SHA256.Digest) -> String {
        hash.map { String(format: "%02x", $0) }.joined()
    }

    private static func snapshot(_ bundle: URL) throws -> Snapshot {
        guard bundle.isFileURL, bundle.pathExtension == "app" else { throw Failure.invalidBundle }
        let root = open(bundle.path, O_RDONLY | O_DIRECTORY | O_NOFOLLOW_ANY | O_CLOEXEC)
        guard root >= 0 else { throw Failure.invalidBundle }
        defer { close(root) }
        var binaries: [String: UInt32] = [
            "Contents/MacOS/RecallApp": UInt32(MH_EXECUTE),
            "Contents/MacOS/recall": UInt32(MH_EXECUTE),
            worker: UInt32(MH_EXECUTE),
            sparkle + "/Versions/B/Sparkle": UInt32(MH_DYLIB),
            sparkle + "/Versions/B/Autoupdate": UInt32(MH_EXECUTE),
            sparkle + "/Versions/B/Updater.app/Contents/MacOS/Updater": UInt32(MH_EXECUTE),
        ]
        var links = [String: (target: String, physical: String)]()
        for name in frameworks.keys {
            let base = "Contents/Frameworks/\(name).framework/"
            binaries[base + "Versions/A/" + name] = UInt32(MH_DYLIB)
            links[base + "Versions/Current"] = ("A", base + "Versions/A")
            for leaf in [name, "Resources", "Headers", "Modules"] {
                links[base + leaf] = ("Versions/Current/" + leaf, base + "Versions/A/" + leaf)
            }
        }
        links[sparkle + "/Versions/Current"] = ("B", sparkle + "/Versions/B")
        for leaf in sparkleLinks {
            links[sparkle + "/" + leaf] = (
                "Versions/Current/" + leaf, sparkle + "/Versions/B/" + leaf
            )
        }
        var result = Snapshot()
        var failed = false
        guard
            let entries = FileManager.default.enumerator(
                at: bundle,
                includingPropertiesForKeys: [],
                errorHandler: { _, _ in
                    failed = true
                    return false
                }
            )
        else { throw Failure.invalidBundle }
        for case let url as URL in entries {
            let path = String(url.path.dropFirst(bundle.path.count + 1))
            var info = stat()
            if let link = links[path] {
                let destination = try FileManager.default.destinationOfSymbolicLink(
                    atPath: url.path
                )
                guard destination == link.target,
                    fstatat(root, link.physical, &info, AT_SYMLINK_NOFOLLOW_ANY) == 0
                else { throw Failure.invalidBundle }
                result.files[path] = link.target
                continue
            }
            guard fstatat(root, path, &info, AT_SYMLINK_NOFOLLOW_ANY) == 0,
                !path.hasPrefix(sparkle + "/") || permitsSparkle(path, mode: info.st_mode, binaries)
            else { throw Failure.invalidBundle }
            if info.st_mode & S_IFMT == S_IFDIR { continue }
            guard info.st_mode & S_IFMT == S_IFREG, info.st_nlink == 1 else {
                throw Failure.invalidBundle
            }
            let fd = openat(root, path, O_RDONLY | O_NOFOLLOW_ANY | O_CLOEXEC | O_NONBLOCK)
            guard fd >= 0 else { throw Failure.invalidBundle }
            let file = FileHandle(fileDescriptor: fd)
            defer { try? file.close() }
            var hash = SHA256()
            var count = 0
            while let chunk = try file.read(upToCount: 1024 * 1024), !chunk.isEmpty {
                if count == 0, let kind = binaries[path] {
                    guard info.st_mode & 0o111 != 0 else { throw Failure.invalidBundle }
                    try validateHeader(
                        chunk,
                        kind: kind,
                        universal: kind == UInt32(MH_DYLIB) || path.hasPrefix(sparkle + "/"),
                        fd: fd,
                        size: info.st_size
                    )
                }
                count += chunk.count
                if path == "Contents/Info.plist" {
                    guard count <= 1024 * 1024 else { throw Failure.invalidBundle }
                    result.plist.append(chunk)
                }
                hash.update(data: chunk)
            }
            guard count == info.st_size, count > 0 || binaries[path] == nil,
                result.files[path] == nil
            else { throw Failure.invalidBundle }
            result.files[path] = "\(info.st_mode):\(hex(hash.finalize()))"
        }
        let digest = result.files[worker] != nil
        guard !failed, !result.plist.isEmpty, result.files["Contents/MacOS/RecallApp"] != nil,
            result.files["Contents/MacOS/recall"] != nil,
            !result.files.keys.contains(where: {
                $0.hasPrefix("Contents/MacOS/") && binaries[$0] == nil
            })
        else { throw Failure.invalidBundle }
        for name in frameworks.keys {
            let base = "Contents/Frameworks/\(name).framework/"
            if name == "llama", !digest {
                guard !result.files.keys.contains(where: { $0.hasPrefix(base) }) else {
                    throw Failure.invalidBundle
                }
                continue
            }
            for path in [
                "Versions/Current", "Resources", name, "Versions/A/" + name,
                "Versions/A/Resources/Info.plist",
            ] where result.files[base + path] == nil {
                throw Failure.invalidBundle
            }
        }
        if result.files.keys.contains(where: { $0.hasPrefix(sparkle + "/") }) {
            for path in sparkleRequired where result.files[sparkle + "/" + path] == nil {
                throw Failure.invalidBundle
            }
        }
        return result
    }

    private static func permitsSparkle(
        _ path: String,
        mode: mode_t,
        _ binaries: [String: UInt32]
    ) -> Bool {
        let rest = path.dropFirst(sparkle.count + 1)
        let parts = rest.split(separator: "/", omittingEmptySubsequences: false)
        let nested = [".xpc", ".app", ".framework", ".bundle", ".appex", ".plugin"]
        let helper = "Versions/B/Updater.app/Contents/MacOS/"
        guard rest.hasPrefix("Versions/B/") else {
            return mode & S_IFMT == S_IFDIR && (rest == "Versions" || rest == "Versions/B")
        }
        return parts.enumerated().allSatisfy { index, part in
            part != "XPCServices"
                && (!nested.contains(where: { part.hasSuffix($0) })
                    || (index == 2 && part == "Updater.app"))
        }
            && (!rest.hasPrefix(helper) || binaries[path] != nil)
            && (mode & S_IFMT == S_IFDIR || mode & 0o111 == 0 || binaries[path] != nil)
    }

    private static func validateHeader(
        _ chunk: Data,
        kind: UInt32,
        universal: Bool,
        fd: Int32,
        size: off_t
    ) throws {
        let headerSize = MemoryLayout<mach_header_64>.size
        guard chunk.count >= headerSize else { throw Failure.unsupportedArchitecture }
        let header = chunk.withUnsafeBytes { $0.loadUnaligned(as: mach_header_64.self) }
        if header.magic == MH_MAGIC_64, header.cputype == CPU_TYPE_ARM64,
            header.cpusubtype == CPU_SUBTYPE_ARM64_ALL, header.filetype == kind
        {
            return
        }
        let fat = chunk.withUnsafeBytes { $0.loadUnaligned(as: fat_header.self) }
        let offset = MemoryLayout<fat_header>.size
        let stride = MemoryLayout<fat_arch>.size
        guard universal, fat.magic == FAT_CIGAM, fat.nfat_arch.bigEndian == 2,
            chunk.count >= offset + 2 * stride
        else { throw Failure.unsupportedArchitecture }
        var expected: Set<cpu_type_t> = [CPU_TYPE_X86_64, CPU_TYPE_ARM64]
        for index in 0..<2 {
            let arch = chunk.withUnsafeBytes {
                $0.loadUnaligned(fromByteOffset: offset + index * stride, as: fat_arch.self)
            }
            let start = off_t(arch.offset.bigEndian)
            let length = off_t(arch.size.bigEndian)
            var slice = mach_header_64()
            guard expected.remove(arch.cputype.bigEndian) != nil, length >= headerSize,
                start + length <= size, pread(fd, &slice, headerSize, start) == headerSize,
                slice.magic == MH_MAGIC_64, slice.filetype == kind,
                slice.cputype == arch.cputype.bigEndian,
                slice.cpusubtype == arch.cpusubtype.bigEndian,
                slice.cputype != CPU_TYPE_ARM64 || slice.cpusubtype == CPU_SUBTYPE_ARM64_ALL
            else { throw Failure.unsupportedArchitecture }
        }
    }
}
