import CryptoKit
import Foundation
import RecallCore
import RecallStorage
import Testing

@testable import RecallKit

private func enroll(
    _ fixture: StagedApp,
    key: Data,
    sequence: String,
    revision: String,
    channel: String = "personal"
) throws -> StagedApp {
    var app = fixture
    app.info["RecallRevision"] = String(repeating: revision, count: 40)
    app.info["RecallUpdateChannel"] = channel
    app.info["RecallUpdateReviewKey"] = key.base64EncodedString()
    app.info["RecallUpdateSequence"] = sequence
    try app.save()
    return app
}

@Suite
struct UpdateChannelTests {
    @Test(arguments: ["missing", "new-key", "new-channel", "unchanged-order", "older"])
    func rejectsLossOfUpdateContinuity(_ change: String) throws {
        try staged { original in
            try staged { other in
                let key = Curve25519.Signing.PrivateKey().publicKey.rawRepresentation
                let current = try enroll(original, key: key, sequence: "4", revision: "a")
                var next = try enroll(other, key: key, sequence: "5", revision: "b")
                switch change {
                case "missing":
                    for field in ["Channel", "ReviewKey", "Sequence"] {
                        next.info.removeValue(forKey: "RecallUpdate" + field)
                    }
                case "new-key":
                    let replacement = Curve25519.Signing.PrivateKey().publicKey.rawRepresentation
                    next.info["RecallUpdateReviewKey"] = replacement.base64EncodedString()
                case "new-channel": next.info["RecallUpdateChannel"] = "other"
                case "unchanged-order": next.info["RecallUpdateSequence"] = "4"
                default: next.info["RecallUpdateSequence"] = "3"
                }
                try next.save()
                let identity = UpdateIdentity(check: signed)
                let approval = UpdateCheck.Approval(
                    installed: try identity.inspect(bundle: current.root),
                    candidate: try identity.inspect(bundle: next.root)
                )
                #expect(throws: UpdateIdentity.Failure.identityMismatch) {
                    try identity.verifyUpgrade(
                        installed: current.root,
                        candidate: next.root,
                        approval: approval
                    )
                }
            }
        }
    }
}

private struct PendingPair {
    let key = Curve25519.Signing.PrivateKey()
    let installed: StagedApp
    let candidate: StagedApp
    let preview: StagedUpdatePreview
    let folder: URL
    let file: URL
    let identity = UpdateIdentity(check: signed)
    let now = Date(timeIntervalSince1970: 1_800_000_000)

    init(_ fixture: StagedApp) throws {
        var app = fixture
        app.info["CFBundleShortVersionString"] = RecallVersion.current
        app.info["CFBundleVersion"] = RecallVersion.current
        app.info["RecallSchemaVersion"] = Schema.latestVersion
        let publicKey = key.publicKey.rawRepresentation
        installed = try enroll(app, key: publicKey, sequence: "4", revision: "a")
        let directory = fixture.root.deletingLastPathComponent()
        let source = StagedUpdatePreview(
            info: installed.info,
            bundle: installed.root,
            dataDirectory: directory
        )
        preview = try #require(source)
        folder = directory.appendingPathComponent("pending-update", isDirectory: true)
        file = folder.appendingPathComponent("review.json")
        try FileManager.default.createDirectory(
            at: folder,
            withIntermediateDirectories: false,
            attributes: [.posixPermissions: 0o700]
        )
        let target = StagedApp(
            root: folder.appendingPathComponent("Alternate.app", isDirectory: true),
            info: app.info
        )
        try target.assemble()
        candidate = try enroll(target, key: publicKey, sequence: "5", revision: "b")
    }

    func seal(
        using other: Curve25519.Signing.PrivateKey? = nil,
        sequence: UInt64 = 5,
        issued: Int64 = 1_799_999_990,
        expires: Int64 = 1_800_000_060
    ) throws {
        let payload = UpdateAssessment.Review(
            channel: "personal",
            installed: try identity.inspect(bundle: installed.root),
            candidate: try identity.inspect(bundle: candidate.root),
            installedSequence: 4,
            candidateSequence: sequence,
            issuedAt: issued,
            expiresAt: expires
        )
        let review = UpdateAssessment.SignedReview(
            payload: payload,
            signature: try (other ?? key).signature(for: payload.signingBytes())
        )
        try review.encodedForStaging().write(to: file, options: .atomic)
        try FileManager.default.setAttributes([.posixPermissions: 0o600], ofItemAtPath: file.path)
    }

    func check() -> StagedUpdatePreview.Status {
        preview.inspect(identity: identity, now: { now })
    }
}

@Suite
struct StagedUpdatePreviewTests {
    @Test func noProfileOrTestBundleDoesNotEnroll() throws {
        try staged { fixture in
            let pair = try PendingPair(fixture)
            func enabled(_ info: [String: Any]) -> Bool {
                StagedUpdatePreview(info: info, bundle: fixture.root, dataDirectory: pair.folder)
                    != nil
            }
            var info = pair.installed.info
            #expect(enabled(info))
            for field in ["Channel", "ReviewKey", "Sequence"] {
                var partial = info
                partial.removeValue(forKey: "RecallUpdate" + field)
                #expect(!enabled(partial))
                info.removeValue(forKey: "RecallUpdate" + field)
            }
            #expect(!enabled(info))
            var verification = pair.installed.info
            verification["RecallVerificationOnly"] = true
            verification["RecallVerificationRevision"] = verification.removeValue(
                forKey: "RecallRevision"
            )
            verification.removeValue(forKey: "RecallSchemaVersion")
            #expect(!enabled(verification))
        }
    }

    @Test func invalidReleaseMetadataNeverEnablesUpdates() throws {
        try staged { fixture in
            let pair = try PendingPair(fixture)
            for (field, values) in [
                ("Sequence", ["0", "01", "+4", "-2", "18446744073709551616"]),
                ("Channel", ["/", " ", ".dev", "te\nst", String(repeating: "x", count: 65)]),
                ("ReviewKey", ["", "bad", Data(count: 32).base64EncodedString()]),
            ] {
                for value in values {
                    var info = pair.installed.info
                    info["RecallUpdate" + field] = value
                    #expect(throws: UpdateIdentity.Failure.invalidBundle) {
                        try UpdateChannel(info: info)
                    }
                }
            }
        }
    }

    @Test func absentStageSkipsHeavyChecksAndVerifiesWhenTheReviewArrives() throws {
        try staged { fixture in
            let pair = try PendingPair(fixture)
            let forbid = UpdateIdentity { _ in
                Issue.record("No bundle verification expected without a review")
                throw UpdateIdentity.Failure.invalidSignature
            }
            let initial = pair.preview.inspect(identity: forbid, now: { pair.now })
            #expect(initial == .empty)
            try pair.seal()
            #expect(
                pair.check()
                    == .verified(
                        revision: String(repeating: "b", count: 40),
                        checkedAt: pair.now,
                        expiresAt: pair.now.addingTimeInterval(60)
                    )
            )
            #expect(
                pair.preview.inspect(identity: UpdateIdentity(), now: { pair.now }) == .unavailable
            )
            try FileManager.default.removeItem(at: pair.folder)
            #expect(pair.check() == .empty)
        }
    }

    @Test(arguments: [
        "wrongKey", "future", "expired", "sequence", "tampered", "permissions", "schema", "same",
    ])
    func refusesInvalidStage(_ reason: String) throws {
        try staged { fixture in
            let pair = try PendingPair(fixture)
            var target = pair.candidate
            switch reason {
            case "wrongKey": try pair.seal(using: .init())
            case "future": try pair.seal(issued: 1_800_000_001)
            case "expired": try pair.seal(expires: 1_800_000_000)
            case "sequence": try pair.seal(sequence: 6)
            case "tampered":
                try pair.seal()
                try target.write(Data([1]), "Resources/asset")
            case "permissions":
                try pair.seal()
                try FileManager.default.setAttributes(
                    [.posixPermissions: 0o644],
                    ofItemAtPath: pair.file.path
                )
            default:
                if reason == "schema" {
                    target.info["RecallSchemaVersion"] = Schema.latestVersion + 1
                } else {
                    target.info["RecallRevision"] = pair.installed.info["RecallRevision"]
                }
                try target.save()
                try pair.seal()
            }
            #expect(pair.check() == .unavailable)
        }
    }

    @Test func refusesChangedReviewOrClockDuringVerification() throws {
        try staged { fixture in
            let pair = try PendingPair(fixture)
            try pair.seal()
            for interval in [60.0, -1] {
                var time = pair.now
                let status = pair.preview.inspect(identity: pair.identity) {
                    defer { time = time.addingTimeInterval(interval) }
                    return time
                }
                #expect(status == .unavailable)
            }
            var changed = false
            let checking = UpdateIdentity { url in
                if !changed {
                    changed = true
                    try pair.seal(expires: 1_800_000_120)
                }
                return signed(url)
            }
            #expect(pair.preview.inspect(identity: checking, now: { pair.now }) == .unavailable)
            #expect(changed)
        }
    }

    @Test func rejectsAChangedBundleIdentifierOrSchemaUnderTheRunningRevision() throws {
        try staged { fixture in
            let pair = try PendingPair(fixture)
            var disk = pair.installed
            disk.info["RecallSchemaVersion"] = Schema.latestVersion + 1
            try disk.save()
            #expect(pair.check() == .unavailable)
            disk = pair.installed
            disk.info["CFBundleIdentifier"] = "example.unrelated"
            try disk.save()
            #expect(pair.check() == .unavailable)
        }
    }

    @Test func distinguishesNewOnDiskRevisionFromRunningAndPending() throws {
        try staged { fixture in
            let pair = try PendingPair(fixture)
            try pair.seal()
            _ = try enroll(
                pair.installed,
                key: pair.key.publicKey.rawRepresentation,
                sequence: "6",
                revision: "c"
            )
            #expect(pair.check() == .onDisk(revision: String(repeating: "c", count: 40)))
            let rejecting = UpdateIdentity { _ in throw UpdateIdentity.Failure.invalidSignature }
            #expect(pair.preview.inspect(identity: rejecting, now: { pair.now }) == .unavailable)
        }
    }
}
