import Darwin
import Foundation
import Testing

@testable import RecallKit

private enum InspectionFailure: Error {
    case staging, unchangedRevision, unexpectedDecision, signatureControl
}

private func stagingDirectory(_ token: String) throws -> URL {
    guard let id = UUID(uuidString: token), id.uuidString == token else {
        throw InspectionFailure.staging
    }
    var buffer = [CChar](repeating: 0, count: Int(PATH_MAX))
    let count = confstr(Int32(_CS_DARWIN_USER_TEMP_DIR), &buffer, Int(PATH_MAX))
    guard count > 1, count <= buffer.count, let path = realpath(buffer, nil) else {
        throw InspectionFailure.staging
    }
    defer { free(path) }
    let directory = URL(fileURLWithPath: String(cString: path), isDirectory: true)
        .appendingPathComponent("update-inspection-" + id.uuidString, isDirectory: true)
    let fd = open(directory.path, O_RDONLY | O_DIRECTORY | O_NOFOLLOW_ANY | O_CLOEXEC)
    guard fd >= 0 else { throw InspectionFailure.staging }
    defer { close(fd) }
    var info = stat()
    guard fstat(fd, &info) == 0, info.st_uid == geteuid(), info.st_mode & 0o077 == 0 else {
        throw InspectionFailure.staging
    }
    return directory
}

private func checkSignatureControls(_ directory: URL, candidate: URL) throws {
    let verifier = UpdateIdentity()
    let files = FileManager.default
    let seal = "Contents/_CodeSignature/CodeResources"
    let cli = "Contents/MacOS/recall"
    let paths = Set(try files.subpathsOfDirectory(atPath: candidate.path))
    guard paths.contains(seal), paths.contains(cli) else {
        throw InspectionFailure.signatureControl
    }

    for name in ["MissingSeal.app", "TamperedCLI.app"] {
        let control = directory.appendingPathComponent(name, isDirectory: true)
        do {
            _ = try verifier.inspect(bundle: control)
            throw InspectionFailure.signatureControl
        } catch UpdateIdentity.Failure.invalidSignature {}

        let expected = name == "MissingSeal.app" ? paths.subtracting([seal]) : paths
        guard Set(try files.subpathsOfDirectory(atPath: control.path)) == expected else {
            throw InspectionFailure.signatureControl
        }
        for path in expected.union(["."]) {
            let original = candidate.appendingPathComponent(path)
            let staged = control.appendingPathComponent(path)
            var lhs = stat()
            var rhs = stat()
            guard lstat(original.path, &lhs) == 0, lstat(staged.path, &rhs) == 0,
                lhs.st_mode == rhs.st_mode, lhs.st_uid == rhs.st_uid, lhs.st_gid == rhs.st_gid
            else { throw InspectionFailure.signatureControl }
            switch lhs.st_mode & S_IFMT {
            case S_IFDIR:
                continue
            case S_IFLNK:
                guard
                    try files.destinationOfSymbolicLink(atPath: original.path)
                        == files.destinationOfSymbolicLink(atPath: staged.path)
                else { throw InspectionFailure.signatureControl }
            case S_IFREG:
                if name == "TamperedCLI.app", path == cli {
                    var bytes = try Data(contentsOf: original)
                    guard bytes.count > 4096 else { throw InspectionFailure.signatureControl }
                    bytes[4096] ^= 1
                    guard try Data(contentsOf: staged) == bytes else {
                        throw InspectionFailure.signatureControl
                    }
                } else if !files.contentsEqual(atPath: original.path, andPath: staged.path) {
                    throw InspectionFailure.signatureControl
                }
            default:
                throw InspectionFailure.signatureControl
            }
        }
    }
}

private struct Inspection: Encodable {
    let installedRevision: String
    let candidateRevision: String
    let installedSchema: Int
    let candidateSchema: Int
    let sameTeam: Bool
    let samePermissions: Bool
    let compatibleIncludingFeatures: Bool
    let manual: String
    let daily: String
    let rejectedMissingSealAndTamperedCLI: Bool
}

private func inspectStagedPair(_ directory: URL) throws {
    let installed = directory.appendingPathComponent("Installed.app", isDirectory: true)
    let candidate = directory.appendingPathComponent("Candidate.app", isDirectory: true)
    let verifier = UpdateIdentity()
    let old = try verifier.inspect(bundle: installed)
    let new = try verifier.inspect(bundle: candidate)
    guard old.revision != new.revision else { throw InspectionFailure.unchangedRevision }
    let check = UpdateCheck(installed: old, candidate: new, approval: nil, benchmark: .inactive)
    let now = Date(timeIntervalSince1970: 1_800_000_000)
    let manual = check.decision(at: now, trigger: .manual)
    let daily = check.decision(at: now, trigger: .daily(lastCheck: nil))
    guard manual == .unreviewed, daily == .unreviewed else {
        throw InspectionFailure.unexpectedDecision
    }
    let observed = UpdateCheck.Approval(installed: old, candidate: new)
    let compatible: Bool
    do {
        try verifier.verifyUpgrade(installed: installed, candidate: candidate, approval: observed)
        compatible = true
    } catch UpdateIdentity.Failure.identityMismatch {
        compatible = false
    }
    try checkSignatureControls(directory, candidate: candidate)
    let report = Inspection(
        installedRevision: old.revision,
        candidateRevision: new.revision,
        installedSchema: old.schema,
        candidateSchema: new.schema,
        sameTeam: old.team == new.team,
        samePermissions: old.permissionIdentity == new.permissionIdentity,
        compatibleIncludingFeatures: compatible,
        manual: String(describing: manual),
        daily: String(describing: daily),
        rejectedMissingSealAndTamperedCLI: true
    )
    let data = try JSONEncoder().encode(report)
    print("STAGED_UPDATE_V1 " + String(decoding: data, as: UTF8.self))
    #expect(compatible)
}

@Test(.enabled(if: ProcessInfo.processInfo.environment["RECALL_UPDATE_INSPECTION"] != nil))
func inspectSignedUpdateFixtures() {
    do {
        let token = ProcessInfo.processInfo.environment["RECALL_UPDATE_INSPECTION"] ?? ""
        try inspectStagedPair(stagingDirectory(token))
    } catch let failure as InspectionFailure {
        Issue.record("Staged inspection failed: \(failure)")
    } catch let failure as UpdateIdentity.Failure {
        Issue.record("Bundle verification failed: \(failure)")
    } catch {
        Issue.record("Could not inspect disposable fixtures")
    }
}

@Test func stagedInspectionRejectsPathsAsTokens() {
    for token in ["", ".", "../Candidate.app", "Candidate.app", UUID().uuidString + "/.."] {
        #expect(throws: InspectionFailure.staging) { try stagingDirectory(token) }
    }
}
