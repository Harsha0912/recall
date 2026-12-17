import CryptoKit
import Darwin
import Foundation

package struct UpdatePair {
    package enum Refusal: Error, Equatable, CustomStringConvertible {
        case notEnrolled, build, mismatch, current, approval, existing, workspace, failed

        package var description: String {
            switch self {
            case .notEnrolled:
                "This build is not enrolled for local updates."
            case .build:
                "One of the two apps is not a complete, validly signed, enrolled Recall build."
            case .mismatch:
                "The candidate does not continue this build. The signer, permissions, "
                    + "schema, channel, review key or release order differs, or a file changed."
            case .current:
                "The candidate is the revision that is already installed."
            case .approval:
                "The signature does not approve this exact proposal now. The proposal was "
                    + "altered, is not yet valid or has expired, or another key signed it."
            case .existing:
                "This data folder already holds a staged update or update history. "
                    + "Nothing was changed."
            case .workspace:
                "Run this from Current.app inside a private data folder that you own."
            case .failed:
                "The pair could not be read or staged."
            }
        }
    }

    package struct Staged: Equatable {
        package let candidate: String
        package let sequence: UInt64
        package let expiresAt: Date
    }

    private struct Summary: Encodable {
        let channel: String
        let installed: UpdateBuild
        let candidate: UpdateBuild
        let installedSequence: UInt64
        let candidateSequence: UInt64
    }

    let assessment: UpdateAssessment
    let installed: URL
    let now: () -> Date

    init(assessment: UpdateAssessment, installed: URL, now: @escaping () -> Date) {
        self.assessment = assessment
        self.installed = installed
        self.now = now
    }

    package init(info: [String: Any], bundle: URL) throws {
        guard let channel = try? UpdateChannel(info: info),
            let key = try? Curve25519.Signing.PublicKey(rawRepresentation: channel.reviewKey),
            bundle.isFileURL
        else { throw Refusal.notEnrolled }
        self.init(
            assessment: UpdateAssessment(channel: channel.name, publicKey: key),
            installed: bundle,
            now: Date.init
        )
    }

    package func inspect(candidate: URL) throws -> Data {
        try refusing(.current) {
            let pair = try review(candidate, issuedAt: 0, expiresAt: 1)
            let encoder = JSONEncoder()
            encoder.outputFormatting = [.prettyPrinted, .sortedKeys, .withoutEscapingSlashes]
            return try encoder.encode(
                Summary(
                    channel: pair.channel,
                    installed: pair.installed,
                    candidate: pair.candidate,
                    installedSequence: pair.installedSequence,
                    candidateSequence: pair.candidateSequence
                )
            )
        }
    }

    package func proposal(candidate: URL, validMinutes: Int) throws -> Data {
        try refusing(.current) {
            let start = now().timeIntervalSince1970.rounded(.down)
            guard let issued = Int64(exactly: start),
                let expires = Int64(exactly: start + Double(validMinutes) * 60)
            else { throw Refusal.failed }
            return try review(candidate, issuedAt: issued, expiresAt: expires).signingBytes()
        }
    }

    package func stage(
        candidate: URL,
        proposal file: URL,
        signature: Data,
        in dataDirectory: URL
    ) throws -> Staged {
        try refusing(.approval) {
            let workspace = dataDirectory.appendingPathComponent("Current.app", isDirectory: true)
            guard installed.standardizedFileURL.path == workspace.standardizedFileURL.path
            else { throw Refusal.workspace }
            let limit = 16 * 1024
            guard let input = try? FileHandle(forReadingFrom: file),
                let proposal = try? input.read(upToCount: limit + 1), proposal.count <= limit,
                let line = proposal.firstIndex(of: 0x0A),
                let payload = try? JSONDecoder().decode(
                    UpdateAssessment.Review.self,
                    from: proposal[proposal.index(after: line)...]
                ),
                try payload.signingBytes() == proposal
            else { throw Refusal.approval }
            guard payload.installed.revision != payload.candidate.revision
            else { throw Refusal.current }
            func holds(_ name: String) throws -> Bool {
                var info = stat()
                if lstat(dataDirectory.appendingPathComponent(name).path, &info) == 0 {
                    return true
                }
                guard errno == ENOENT else { throw Refusal.workspace }
                return false
            }
            guard try !holds("pending-update"), try !holds("updates.sealed")
            else { throw Refusal.existing }
            do {
                try UpdateProducer(assessment: assessment, now: now).stage(
                    installed: installed,
                    candidate: candidate,
                    review: .init(payload: payload, signature: signature),
                    in: dataDirectory
                )
            } catch UpdateJournal.Failure.conflict {
                throw try holds("pending-update") ? Refusal.existing : Refusal.approval
            }
            return Staged(
                candidate: payload.candidate.revision,
                sequence: payload.candidateSequence,
                expiresAt: Date(timeIntervalSince1970: Double(payload.expiresAt))
            )
        }
    }

    private func review(
        _ candidate: URL,
        issuedAt: Int64,
        expiresAt: Int64
    ) throws -> UpdateAssessment.Review {
        try UpdateProducer(assessment: assessment, now: now).proposal(
            installed: installed,
            candidate: candidate,
            installedSequence: try sequence(installed),
            candidateSequence: try sequence(candidate),
            issuedAt: issuedAt,
            expiresAt: expiresAt
        )
    }

    private func sequence(_ bundle: URL) throws -> UInt64 {
        let plist = bundle.appendingPathComponent("Contents/Info.plist")
        guard
            let data = try? UpdateLocalFile.read(plist, limit: 1024 * 1024, ownerOnly: false),
            let info = try? PropertyListSerialization.propertyList(
                from: data,
                options: [],
                format: nil
            ) as? [String: Any],
            let channel = try UpdateChannel(info: info)
        else { throw UpdateIdentity.Failure.invalidBundle }
        return channel.sequence
    }

    private func refusing<T>(_ ineligible: Refusal, _ body: () throws -> T) throws -> T {
        do {
            return try body()
        } catch let refusal as Refusal {
            throw refusal
        } catch UpdateIdentity.Failure.identityMismatch {
            throw Refusal.mismatch
        } catch is UpdateIdentity.Failure {
            throw Refusal.build
        } catch UpdateJournal.Failure.ineligible {
            throw ineligible
        } catch UpdateJournal.Failure.unavailable {
            throw Refusal.workspace
        } catch {
            throw Refusal.failed
        }
    }
}
