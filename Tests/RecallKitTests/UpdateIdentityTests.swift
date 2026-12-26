import Darwin
import Foundation
import MachO
import Security
import Testing

@testable import RecallKit

typealias Signature = UpdateIdentity.Signature
private typealias Failure = UpdateIdentity.Failure

struct StagedApp {
    let root: URL
    var info: [String: Any] = [
        "CFBundleShortVersionString": "2",
        "CFBundleVersion": "2",
        "CFBundleIdentifier": "example.recorder",
        "CFBundleExecutable": "RecallApp",
        "CFBundlePackageType": "APPL",
        "RecallRevision": String(repeating: "a", count: 40),
        "RecallSchemaVersion": 7,
        "NSMicrophoneUsageDescription": "Record voice",
    ]

    func url(_ path: String) -> URL { root.appendingPathComponent("Contents/" + path) }

    func write(_ data: Data, _ path: String) throws {
        let target = url(path)
        try FileManager.default.createDirectory(
            at: target.deletingLastPathComponent(),
            withIntermediateDirectories: true
        )
        try data.write(to: target)
    }

    func save() throws {
        try write(
            PropertyListSerialization.data(fromPropertyList: info, format: .binary, options: 0),
            "Info.plist"
        )
    }

    func binary(_ path: String, cpu: cpu_type_t = CPU_TYPE_ARM64, kind: UInt32 = UInt32(MH_EXECUTE))
        throws
    {
        var header = mach_header_64()
        header.magic = MH_MAGIC_64
        header.cputype = cpu
        header.cpusubtype = CPU_SUBTYPE_ARM64_ALL
        header.filetype = kind
        try write(withUnsafeBytes(of: header) { Data($0) }, path)
        try FileManager.default.setAttributes(
            [.posixPermissions: 0o755],
            ofItemAtPath: url(path).path
        )
    }

    func framework(_ name: String) throws {
        let base = "Frameworks/\(name).framework/"
        try binary(base + "Versions/A/" + name, kind: UInt32(MH_DYLIB))
        try write(Data("metadata".utf8), base + "Versions/A/Resources/Info.plist")
        for (link, target) in [
            "Versions/Current": "A", name: "Versions/Current/" + name,
            "Resources": "Versions/Current/Resources",
        ] {
            try FileManager.default.createSymbolicLink(
                atPath: url(base + link).path,
                withDestinationPath: target
            )
        }
    }

    func universal(_ path: String, kind: UInt32) throws {
        let fat = fat_header(magic: FAT_CIGAM, nfat_arch: UInt32(2).bigEndian)
        var data = withUnsafeBytes(of: fat) { Data($0) }
        var payload = Data()
        for cpu in [CPU_TYPE_X86_64, CPU_TYPE_ARM64] {
            var slice = mach_header_64()
            slice.magic = MH_MAGIC_64
            slice.filetype = kind
            slice.cputype = cpu
            slice.cpusubtype =
                cpu == CPU_TYPE_ARM64 ? CPU_SUBTYPE_ARM64_ALL : CPU_SUBTYPE_X86_64_ALL
            var arch = fat_arch()
            arch.cputype = cpu.bigEndian
            arch.cpusubtype = slice.cpusubtype.bigEndian
            arch.offset = UInt32(48 + payload.count).bigEndian
            arch.size = UInt32(MemoryLayout<mach_header_64>.size).bigEndian
            data.append(withUnsafeBytes(of: arch) { Data($0) })
            payload.append(withUnsafeBytes(of: slice) { Data($0) })
        }
        data.append(payload)
        try write(data, path)
        try FileManager.default.setAttributes(
            [.posixPermissions: 0o755],
            ofItemAtPath: url(path).path
        )
    }

    func sparkle() throws {
        let base = "Frameworks/Sparkle.framework/"
        try universal(base + "Versions/B/Sparkle", kind: UInt32(MH_DYLIB))
        try universal(base + "Versions/B/Autoupdate", kind: UInt32(MH_EXECUTE))
        try universal(
            base + "Versions/B/Updater.app/Contents/MacOS/Updater",
            kind: UInt32(MH_EXECUTE)
        )
        for file in [
            "Versions/B/Resources/Info.plist", "Versions/B/Headers/Sparkle.h",
            "Versions/B/Modules/module.modulemap", "Versions/B/PrivateHeaders/SPUUpdater.h",
            "Versions/B/_CodeSignature/CodeResources", "Versions/B/Updater.app/Contents/Info.plist",
            "Versions/B/Updater.app/Contents/PkgInfo",
            "Versions/B/Updater.app/Contents/_CodeSignature/CodeResources",
        ] {
            try write(Data("metadata".utf8), base + file)
        }
        try FileManager.default.createSymbolicLink(
            atPath: url(base + "Versions/Current").path,
            withDestinationPath: "B"
        )
        for leaf in [
            "Sparkle", "Autoupdate", "Updater.app", "Resources", "Headers", "Modules",
            "PrivateHeaders",
        ] {
            try FileManager.default.createSymbolicLink(
                atPath: url(base + leaf).path,
                withDestinationPath: "Versions/Current/" + leaf
            )
        }
    }

    func assemble() throws {
        try save()
        try binary("MacOS/RecallApp")
        try binary("MacOS/recall")
        try framework("SQLCipher")
    }
}

func staged(_ body: (StagedApp) throws -> Void) throws {
    let temporary = try #require(realpath(FileManager.default.temporaryDirectory.path, nil))
    defer { free(temporary) }
    let folder = URL(fileURLWithPath: String(cString: temporary), isDirectory: true)
        .appendingPathComponent(UUID().uuidString)
    defer { try? FileManager.default.removeItem(at: folder) }
    let app = StagedApp(root: folder.appendingPathComponent("Fixture.app", isDirectory: true))
    try app.assemble()
    try body(app)
}

func signed(_ url: URL) -> Signature {
    let id =
        [
            "SQLCipher.framework": "net.zetetic.SQLCipher",
            "llama.framework": "org.ggml.llama",
            "recall-digest-worker": "example.recorder.digest-worker",
            "Sparkle.framework": "org.sparkle-project.Sparkle",
            "Autoupdate": "org.sparkle-project.Sparkle.Autoupdate",
            "Updater.app": "org.sparkle-project.Sparkle.Updater",
        ][url.lastPathComponent] ?? "example.recorder"
    return Signature(
        identifier: id,
        team: "TEST",
        requirement: Data("requirement".utf8),
        entitlements: id == "example.recorder" ? Data("audio".utf8) : nil,
        flags: .runtime
    )
}

@Test func identityPinsRevisionVersionSchemaAndEveryFile() throws {
    try staged { fixture in
        var app = fixture
        let checker = UpdateIdentity(check: signed)
        let accepted = try checker.inspect(bundle: app.root)
        #expect(accepted.version == "2")
        #expect(accepted.revision == String(repeating: "a", count: 40))
        #expect(accepted.schema == 7)
        #expect(try checker.verify(bundle: app.root, approved: accepted) == accepted)
        #expect(throws: Failure.invalidSignature) { try UpdateIdentity().inspect(bundle: app.root) }
        try app.write(Data([42]), "Resources/asset")
        #expect(throws: Failure.identityMismatch) {
            try checker.verify(bundle: app.root, approved: accepted)
        }
        try FileManager.default.removeItem(at: app.url("Resources/asset"))
        app.info["RecallRevision"] = String(repeating: "b", count: 40)
        try app.save()
        #expect(throws: Failure.identityMismatch) {
            try checker.verify(bundle: app.root, approved: accepted)
        }
        app.info.removeValue(forKey: "RecallRevision")
        try app.save()
        #expect(throws: Failure.invalidBundle) { try checker.inspect(bundle: app.root) }
    }
}

@Test func identityRejectsWrongSignerOrPermissionDrift() throws {
    try staged { fixture in
        var app = fixture
        let checker = UpdateIdentity(check: signed)
        let accepted = try checker.inspect(bundle: app.root)
        for field in ["id", "team", "entitlements", "requirement"] {
            let changed = UpdateIdentity { url in
                let value = signed(url)
                guard url.lastPathComponent == "recall" else { return value }
                return Signature(
                    identifier: field == "id" ? "other" : value.identifier,
                    team: field == "team" ? "other" : value.team,
                    requirement: field == "requirement" ? Data([3]) : value.requirement,
                    entitlements: field == "entitlements" ? Data([4]) : value.entitlements
                )
            }
            #expect(throws: Failure.identityMismatch) {
                try changed.verify(bundle: app.root, approved: accepted)
            }
        }
        app.info["NSMicrophoneUsageDescription"] = "Different purpose"
        try app.save()
        #expect(
            try checker.inspect(bundle: app.root).permissionIdentity != accepted.permissionIdentity
        )
    }
}

@Test func identityRejectsUnsupportedMissingAndRedirectedComponents() throws {
    try staged { app in
        let checker = UpdateIdentity(check: signed)
        let alias = app.root.deletingLastPathComponent().appendingPathComponent("Alias.app")
        try FileManager.default.createSymbolicLink(at: alias, withDestinationURL: app.root)
        #expect(throws: Failure.invalidBundle) { try checker.inspect(bundle: alias) }
        let parent = app.root.deletingLastPathComponent()
        let redirected = parent.appendingPathComponent("Alias", isDirectory: true)
        try FileManager.default.createSymbolicLink(at: redirected, withDestinationURL: parent)
        #expect(throws: Failure.invalidBundle) {
            try checker.inspect(bundle: redirected.appendingPathComponent("Fixture.app"))
        }
        try app.binary("MacOS/recall", cpu: CPU_TYPE_X86_64)
        #expect(throws: Failure.unsupportedArchitecture) { try checker.inspect(bundle: app.root) }
        let cli = app.url("MacOS/recall")
        try FileManager.default.removeItem(at: cli)
        #expect(throws: Failure.invalidBundle) { try checker.inspect(bundle: app.root) }
        try FileManager.default.createSymbolicLink(
            atPath: cli.path,
            withDestinationPath: "RecallApp"
        )
        #expect(throws: Failure.invalidBundle) { try checker.inspect(bundle: app.root) }
        try FileManager.default.removeItem(at: cli)
        try app.binary("MacOS/recall")
        let link = app.url("Frameworks/SQLCipher.framework/Versions/Current")
        try FileManager.default.removeItem(at: link)
        try FileManager.default.createSymbolicLink(
            atPath: link.path,
            withDestinationPath: "../Versions/A"
        )
        #expect(throws: Failure.invalidBundle) { try checker.inspect(bundle: app.root) }
    }
}

@Test func identityRejectsChangesDuringVerification() throws {
    try staged { app in
        let checker = UpdateIdentity { url in
            try app.write(Data([1]), "Resources/late")
            return signed(url)
        }
        #expect(throws: Failure.identityMismatch) { try checker.inspect(bundle: app.root) }
    }
}

@Test(arguments: ["drive", "digest"])
func identityPreservesInstalledFeatures(feature: String) throws {
    try staged { original in
        try staged { fixture in
            var candidate = fixture
            let checker = UpdateIdentity(check: signed)
            if feature == "drive" {
                candidate.info["RecallGoogleClientID"] = "fixture"
                try candidate.save()
                #expect(throws: Failure.invalidBundle) {
                    try checker.inspect(bundle: candidate.root)
                }
                candidate.info["RecallGoogleClientSecret"] = "fixture"
                try candidate.save()
            } else {
                try candidate.binary("MacOS/recall-digest-worker")
                #expect(throws: Failure.invalidBundle) {
                    try checker.inspect(bundle: candidate.root)
                }
                try candidate.framework("llama")
            }
            let base = try checker.inspect(bundle: original.root)
            let enhanced = try checker.inspect(bundle: candidate.root)
            try checker.verifyUpgrade(
                installed: original.root,
                candidate: candidate.root,
                approval: .init(installed: base, candidate: enhanced)
            )
            #expect(throws: Failure.identityMismatch) {
                try checker.verifyUpgrade(
                    installed: candidate.root,
                    candidate: original.root,
                    approval: .init(installed: enhanced, candidate: base)
                )
            }
        }
    }
}

@Test func identityValidatesEveryUniversalSliceAndPinsBinaryContents() throws {
    try staged { app in
        let verifier = UpdateIdentity(check: signed)
        let file = "Frameworks/SQLCipher.framework/Versions/A/SQLCipher"
        var fat = fat_header(magic: FAT_CIGAM, nfat_arch: UInt32(2).bigEndian)
        var data = withUnsafeBytes(of: fat) { Data($0) }
        var payload = Data()
        for cpu in [CPU_TYPE_X86_64, CPU_TYPE_ARM64] {
            var slice = mach_header_64()
            slice.magic = MH_MAGIC_64
            slice.filetype = UInt32(MH_DYLIB)
            slice.cputype = cpu
            slice.cpusubtype =
                cpu == CPU_TYPE_ARM64 ? CPU_SUBTYPE_ARM64_ALL : CPU_SUBTYPE_X86_64_ALL
            var arch = fat_arch()
            arch.cputype = cpu.bigEndian
            arch.cpusubtype = slice.cpusubtype.bigEndian
            arch.offset = UInt32(48 + payload.count).bigEndian
            arch.size = UInt32(MemoryLayout<mach_header_64>.size).bigEndian
            data.append(withUnsafeBytes(of: arch) { Data($0) })
            payload.append(withUnsafeBytes(of: slice) { Data($0) })
        }
        data.append(payload)
        try app.write(data, file)
        let accepted = try verifier.inspect(bundle: app.root)
        data[data.count - 1] ^= 1
        try app.write(data, file)
        #expect(throws: Failure.identityMismatch) {
            try verifier.verify(bundle: app.root, approved: accepted)
        }
        data.removeLast()
        try app.write(data, file)
        #expect(throws: Failure.unsupportedArchitecture) { try verifier.inspect(bundle: app.root) }
    }
}

@Test func identityRejectsInstalledMutationWhileCheckingCandidate() throws {
    try staged { installed in
        try staged { candidate in
            try candidate.write(Data([1]), "Resources/version")
            let baseline = UpdateIdentity(check: signed)
            let approval = UpdateCheck.Approval(
                installed: try baseline.inspect(bundle: installed.root),
                candidate: try baseline.inspect(bundle: candidate.root)
            )
            let verifier = UpdateIdentity { url in
                if url.path == candidate.root.path {
                    try installed.write(Data([2]), "Resources/changed")
                }
                return signed(url)
            }
            #expect(throws: Failure.identityMismatch) {
                try verifier.verifyUpgrade(
                    installed: installed.root,
                    candidate: candidate.root,
                    approval: approval
                )
            }
        }
    }
}

@Test func identityAcceptsSparkleWithoutChangingOlderApps() throws {
    try staged { original in
        try staged { candidate in
            let checker = UpdateIdentity(check: signed)
            let base = try checker.inspect(bundle: original.root)
            try candidate.sparkle()
            let enhanced = try checker.inspect(bundle: candidate.root)
            #expect(enhanced.permissionIdentity == base.permissionIdentity)
            #expect(enhanced.digest != base.digest)
            try checker.verifyUpgrade(
                installed: original.root,
                candidate: candidate.root,
                approval: .init(installed: base, candidate: enhanced)
            )
            for binary in [
                "Sparkle", "Autoupdate", "Updater.app/Contents/MacOS/Updater",
            ] {
                let path = "Frameworks/Sparkle.framework/Versions/B/" + binary
                var data = try Data(contentsOf: candidate.url(path))
                data[data.count - 1] ^= 1
                try candidate.write(data, path)
                #expect(throws: Failure.identityMismatch) {
                    try checker.verify(bundle: candidate.root, approved: enhanced)
                }
                data[data.count - 1] ^= 1
                try candidate.write(data, path)
                #expect(try checker.verify(bundle: candidate.root, approved: enhanced) == enhanced)
            }
        }
    }
}

@Test func identityAcceptsASwiftLibraryAndPinsIt() throws {
    try staged { original in
        try staged { candidate in
            let checker = UpdateIdentity(check: signed)
            let base = try checker.inspect(bundle: original.root)
            let library = "Frameworks/libswiftCompatibilitySpan.dylib"
            try candidate.binary(library, kind: UInt32(MH_DYLIB))
            let next = try checker.inspect(bundle: candidate.root)
            #expect(next.permissionIdentity == base.permissionIdentity)
            #expect(next.digest != base.digest)
            try checker.verifyUpgrade(
                installed: original.root,
                candidate: candidate.root,
                approval: .init(installed: base, candidate: next)
            )
            try checker.verifyUpgrade(
                installed: candidate.root,
                candidate: original.root,
                approval: .init(installed: next, candidate: base)
            )
            try FileManager.default.removeItem(at: candidate.url(library))
            #expect(throws: Failure.identityMismatch) {
                try checker.verify(bundle: candidate.root, approved: next)
            }
        }
    }
}

@Test(arguments: [
    "missing-helper", "missing-updater", "missing-link", "current", "redirected", "outside",
    "substituted", "xpc-folder", "xpc-link", "stray-tool", "stray-updater", "other-version",
    "nested-app", "hard-link",
])
func identityRejectsWrongSparkleLayout(change: String) throws {
    try staged { app in
        try app.sparkle()
        let checker = UpdateIdentity(check: signed)
        let base = "Frameworks/Sparkle.framework/"
        let manager = FileManager.default
        func relink(_ path: String, _ target: String) throws {
            try manager.removeItem(at: app.url(base + path))
            try manager.createSymbolicLink(
                atPath: app.url(base + path).path,
                withDestinationPath: target
            )
        }
        switch change {
        case "missing-helper":
            try manager.removeItem(at: app.url(base + "Versions/B/Autoupdate"))
            try manager.removeItem(at: app.url(base + "Autoupdate"))
        case "missing-updater":
            try manager.removeItem(at: app.url(base + "Versions/B/Updater.app/Contents/MacOS"))
        case "missing-link":
            try manager.removeItem(at: app.url(base + "Updater.app"))
        case "current":
            try relink("Versions/Current", "../Versions/B")
        case "redirected":
            try relink("Autoupdate", "Versions/Current/Updater.app/Contents/MacOS/Updater")
        case "outside":
            try relink("Resources", "../../../MacOS")
        case "substituted":
            try manager.removeItem(at: app.url(base + "Versions/B/Autoupdate"))
            try manager.createSymbolicLink(
                atPath: app.url(base + "Versions/B/Autoupdate").path,
                withDestinationPath: "../../../../MacOS/recall"
            )
        case "xpc-folder":
            try app.binary(
                base + "Versions/B/XPCServices/Installer.xpc/Contents/MacOS/Installer"
            )
        case "xpc-link":
            try manager.createSymbolicLink(
                atPath: app.url(base + "XPCServices").path,
                withDestinationPath: "Versions/Current/XPCServices"
            )
        case "stray-tool":
            try app.binary(base + "Versions/B/Resources/fileop")
        case "stray-updater":
            try app.write(Data([1]), base + "Versions/B/Updater.app/Contents/MacOS/Helper")
        case "other-version":
            try app.write(Data([1]), base + "Versions/A/Resources/Info.plist")
        case "nested-app":
            try app.write(Data([1]), base + "Versions/B/Resources/Other.app/Contents/Info.plist")
        default:
            try manager.removeItem(at: app.url(base + "Versions/B/Resources/Info.plist"))
            try manager.linkItem(
                at: app.url(base + "Versions/B/Headers/Sparkle.h"),
                to: app.url(base + "Versions/B/Resources/Info.plist")
            )
        }
        #expect(throws: Failure.invalidBundle) { try checker.inspect(bundle: app.root) }
    }
}

@Test func identityRequiresSupportedSparkleBinaries() throws {
    try staged { app in
        try app.sparkle()
        let checker = UpdateIdentity(check: signed)
        let helper = "Frameworks/Sparkle.framework/Versions/B/Autoupdate"
        try app.universal(helper, kind: UInt32(MH_DYLIB))
        #expect(throws: Failure.unsupportedArchitecture) { try checker.inspect(bundle: app.root) }
        try app.binary(helper, cpu: CPU_TYPE_X86_64)
        #expect(throws: Failure.unsupportedArchitecture) { try checker.inspect(bundle: app.root) }
        try app.binary(helper)
        _ = try checker.inspect(bundle: app.root)
        try app.universal("MacOS/recall", kind: UInt32(MH_EXECUTE))
        #expect(throws: Failure.unsupportedArchitecture) { try checker.inspect(bundle: app.root) }
    }
}

@Test(arguments: ["Sparkle.framework", "Autoupdate", "Updater.app"])
func identityRejectsWrongSparkleSigner(part: String) throws {
    try staged { app in
        try app.sparkle()
        let accepted = try UpdateIdentity(check: signed).inspect(bundle: app.root)
        for field in ["id", "team", "entitlements", "requirement", "runtime"] {
            let changed = UpdateIdentity { url in
                let value = signed(url)
                guard url.lastPathComponent == part else { return value }
                return Signature(
                    identifier: field == "id" ? "org.sparkle-project.Other" : value.identifier,
                    team: field == "team" ? "OTHER" : value.team,
                    requirement: field == "requirement" ? Data() : value.requirement,
                    entitlements: field == "entitlements" ? Data([4]) : value.entitlements,
                    flags: field == "runtime" ? [] : value.flags
                )
            }
            #expect(throws: Failure.identityMismatch) {
                try changed.verify(bundle: app.root, approved: accepted)
            }
        }
    }
}
