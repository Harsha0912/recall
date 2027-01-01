import CryptoKit
import Darwin
import Foundation
import Testing

@testable import RecallKit

private let epoch: Int64 = 1_800_000_000
private let next = String(repeating: "b", count: 40)

private final class Bench {
    let signer = Curve25519.Signing.PrivateKey()
    let identity = UpdateIdentity(check: signed)
    let original: URL
    let data: URL
    var candidate: StagedApp
    var time = Date(timeIntervalSince1970: Double(epoch))

    init(old: StagedApp, new: StagedApp) throws {
        original = old.root
        candidate = new
        data = old.root.deletingLastPathComponent().appendingPathComponent("data")
        for (var app, sequence) in [(old, "4"), (new, "6")] {
            app.info["RecallUpdateChannel"] = "stable"
            app.info["RecallUpdateReviewKey"] = signer.publicKey.rawRepresentation
                .base64EncodedString()
            app.info["RecallUpdateSequence"] = sequence
            if sequence == "6" {
                app.info["RecallRevision"] = next
                candidate = app
            }
            try app.save()
        }
        try #require(mkdir(data.path, 0o700) == 0)
        try FileManager.default.copyItem(at: old.root, to: installed)
    }

    var installed: URL { data.appendingPathComponent("Current.app", isDirectory: true) }

    var gate: UpdateAssessment {
        UpdateAssessment(channel: "stable", publicKey: signer.publicKey, identity: identity)
    }

    var pair: UpdatePair { pair(gate, installed) }

    func pair(_ gate: UpdateAssessment, _ installed: URL) -> UpdatePair {
        UpdatePair(assessment: gate, installed: installed, now: { self.time })
    }

    func review(expires: Int64 = epoch + 1800) throws -> UpdateAssessment.Review {
        UpdateAssessment.Review(
            channel: "stable",
            installed: try identity.inspect(bundle: installed),
            candidate: try identity.inspect(bundle: candidate.root),
            installedSequence: 4,
            candidateSequence: 6,
            issuedAt: epoch,
            expiresAt: expires
        )
    }

    func file(_ bytes: Data) throws -> URL {
        let file = original.deletingLastPathComponent().appendingPathComponent("proposal")
        try bytes.write(to: file)
        return file
    }

    func snapshot() throws -> [String] {
        var rows: [String] = []
        for path in [""] + (try FileManager.default.subpathsOfDirectory(atPath: data.path)) {
            let url = path.isEmpty ? data : data.appendingPathComponent(path)
            var info = stat()
            try #require(lstat(url.path, &info) == 0)
            var row = "\(path) \(info.st_mode)"
            if info.st_mode & S_IFMT == S_IFREG {
                let digest = SHA256.hash(data: try Data(contentsOf: url))
                row += " " + digest.map { String(format: "%02x", $0) }.joined()
            } else if info.st_mode & S_IFMT == S_IFLNK {
                row += " " + (try FileManager.default.destinationOfSymbolicLink(atPath: url.path))
            }
            rows.append(row)
        }
        return rows.sorted()
    }
}

private func bench(_ body: (Bench) throws -> Void) throws {
    try staged { old in
        try staged { new in
            try body(Bench(old: old, new: new))
        }
    }
}

@Suite
struct UpdatePairTests {
    @Test func signedPairIsStagedOnceForTheExistingReader() throws {
        try bench { bench in
            let pair = bench.pair
            let app = bench.candidate.root
            let before = try bench.snapshot()
            let summary = try #require(
                try JSONSerialization.jsonObject(with: pair.inspect(candidate: app))
                    as? [String: Any]
            )
            #expect(summary["channel"] as? String == "stable")
            #expect(summary["installedSequence"] as? Int == 4)
            #expect(summary["candidateSequence"] as? Int == 6)
            #expect((summary["candidate"] as? [String: Any])?["revision"] as? String == next)

            let expected = try bench.review()
            let bytes = try pair.proposal(candidate: app, validMinutes: 30)
            #expect(bytes == (try expected.signingBytes()))
            #expect(try bench.snapshot() == before)

            let proposal = try bench.file(bytes)
            let approval = try bench.signer.signature(for: bytes)
            bench.time += 60
            let staged = try pair.stage(
                candidate: app,
                proposal: proposal,
                signature: approval,
                in: bench.data
            )
            #expect(staged.candidate == next && staged.sequence == 6)
            #expect(staged.expiresAt == Date(timeIntervalSince1970: Double(epoch + 1800)))
            #expect(
                Set(try FileManager.default.contentsOfDirectory(atPath: bench.data.path))
                    == ["Current.app", "pending-update"]
            )
            let stage = try UpdateStage(
                in: bench.data.appendingPathComponent("pending-update"),
                assessment: bench.gate
            )
            try stage.validate()
            #expect(stage.review.signature == approval)
            #expect(try bench.identity.inspect(bundle: stage.candidate) == expected.candidate)
            try UpdateProducer(assessment: bench.gate, now: { bench.time })
                .verify(
                    stage.review.payload,
                    installed: bench.installed,
                    candidate: stage.candidate
                )

            let after = try bench.snapshot()
            #expect(throws: UpdatePair.Refusal.existing) {
                try pair.stage(
                    candidate: app,
                    proposal: proposal,
                    signature: approval,
                    in: bench.data
                )
            }
            #expect(try bench.snapshot() == after)
        }
    }

    @Test(arguments: ["current", "downgrade", "schema", "unenrolled", "otherKey", "unsigned"])
    func ineligiblePairGetsNoProposalAndCannotBeStaged(_ change: String) throws {
        try bench { bench in
            var expected = UpdatePair.Refusal.mismatch
            var unstaged = expected
            var gate = bench.gate
            switch change {
            case "current":
                bench.candidate.info["RecallRevision"] = String(repeating: "a", count: 40)
                expected = .current
                unstaged = .approval
            case "downgrade":
                bench.candidate.info["RecallUpdateSequence"] = "3"
            case "schema":
                bench.candidate.info["RecallSchemaVersion"] = 8
            case "unenrolled":
                for key in ["RecallUpdateChannel", "RecallUpdateReviewKey", "RecallUpdateSequence"]
                {
                    bench.candidate.info.removeValue(forKey: key)
                }
                expected = .build
            case "otherKey":
                bench.candidate.info["RecallUpdateReviewKey"] = Curve25519.Signing.PrivateKey()
                    .publicKey.rawRepresentation.base64EncodedString()
            default:
                gate = UpdateAssessment(channel: "stable", publicKey: bench.signer.publicKey)
                expected = .build
                unstaged = .build
            }
            try bench.candidate.save()
            let pair = bench.pair(gate, bench.installed)
            let app = bench.candidate.root
            let before = try bench.snapshot()
            #expect(throws: expected) { try pair.inspect(candidate: app) }
            #expect(throws: expected) { try pair.proposal(candidate: app, validMinutes: 30) }

            let forced = try bench.review().signingBytes()
            let proposal = try bench.file(forced)
            let approval = try bench.signer.signature(for: forced)
            #expect(throws: unstaged) {
                try pair.stage(
                    candidate: app,
                    proposal: proposal,
                    signature: approval,
                    in: bench.data
                )
            }
            #expect(try bench.snapshot() == before)
        }
    }

    @Test(
        arguments: [
            "expired", "early", "lapsed", "otherSigner", "altered", "padded", "missing", "changed",
            "journal", "displaced", "shared",
        ]
    )
    func refusedStageLeavesTheDataFolderUntouched(_ change: String) throws {
        try bench { bench in
            var pair = bench.pair
            let app = bench.candidate.root
            var bytes = try pair.proposal(candidate: app, validMinutes: 30)
            var approval = try bench.signer.signature(for: bytes)
            var proposal = try bench.file(bytes)
            var expected = UpdatePair.Refusal.approval
            switch change {
            case "expired":
                bench.time += 1800
            case "early":
                bench.time -= 1
            case "lapsed":
                pair = UpdatePair(assessment: bench.gate, installed: bench.installed) {
                    defer { bench.time += 1800 }
                    return bench.time
                }
            case "otherSigner":
                approval = try Curve25519.Signing.PrivateKey().signature(for: bytes)
            case "altered":
                bytes = try bench.review(expires: epoch + 86_400).signingBytes()
                proposal = try bench.file(bytes)
            case "padded":
                bytes.append(0x0A)
                proposal = try bench.file(bytes)
            case "missing":
                try FileManager.default.removeItem(at: proposal)
                expected = .failed
            case "changed":
                try bench.candidate.write(Data([42]), "Resources/asset")
                expected = .mismatch
            case "journal":
                try Data([1]).write(to: bench.data.appendingPathComponent("updates.sealed"))
                expected = .existing
            case "displaced":
                pair = bench.pair(bench.gate, bench.original)
                expected = .workspace
            default:
                try #require(chmod(bench.data.path, 0o750) == 0)
                expected = .workspace
            }
            let before = try bench.snapshot()
            #expect(throws: expected) {
                try pair.stage(
                    candidate: app,
                    proposal: proposal,
                    signature: approval,
                    in: bench.data
                )
            }
            #expect(try bench.snapshot() == before)
        }
    }

    @Test func enrolledBuildUsesItsOwnKeyAndTheRealSignatureCheck() throws {
        try bench { bench in
            let app = bench.candidate.root
            var info = bench.candidate.info
            let enrolled = try UpdatePair(info: info, bundle: bench.installed)
            #expect(enrolled.assessment.channel == "stable")
            #expect(
                enrolled.assessment.publicKey.rawRepresentation
                    == bench.signer.publicKey.rawRepresentation
            )
            #expect(throws: UpdatePair.Refusal.build) { try enrolled.inspect(candidate: app) }
            info["RecallUpdateSequence"] = "0"
            #expect(throws: UpdatePair.Refusal.notEnrolled) {
                try UpdatePair(info: info, bundle: bench.installed)
            }
            #expect(throws: UpdatePair.Refusal.notEnrolled) {
                try UpdatePair(info: [:], bundle: bench.installed)
            }
        }
    }
}
