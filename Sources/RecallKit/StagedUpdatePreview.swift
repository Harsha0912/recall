import CryptoKit
import Darwin
import Foundation

package struct StagedUpdatePreview: Sendable {
    package enum Status: Equatable, Sendable {
        case empty
        case onDisk(revision: String)
        case verified(revision: String, checkedAt: Date, expiresAt: Date)
        case unavailable
    }

    private let channel: UpdateChannel
    private let running: AppBuildStamp
    private let identifier: String
    private let bundle: URL
    private let directory: URL

    package init?(info: [String: Any], bundle: URL, dataDirectory: URL) {
        guard let running = AppBuildStamp(info: info), !running.verificationOnly,
            let channel = try? UpdateChannel(info: info),
            let identifier = info["CFBundleIdentifier"] as? String, !identifier.isEmpty,
            bundle.isFileURL, bundle.host(percentEncoded: false)?.isEmpty != false,
            bundle.pathExtension == "app", !bundle.path.utf8.contains(0),
            dataDirectory.isFileURL, dataDirectory.host(percentEncoded: false)?.isEmpty != false
        else { return nil }
        self.channel = channel
        self.running = running
        self.identifier = identifier
        self.bundle = bundle
        directory = dataDirectory.appendingPathComponent("pending-update", isDirectory: true)
    }

    package func inspect() -> Status {
        inspect(identity: UpdateIdentity(), now: Date.init)
    }

    package func inspectAndRecord() -> Status {
        let status = inspect()
        let data = directory.deletingLastPathComponent()
        let enrolled = data.appendingPathComponent(UpdateEnrollment.fileName).path
        if access(enrolled, F_OK) != 0 {
            try? receipt(status, at: Date()).publish(in: data)
        }
        return status
    }

    func receipt(_ status: Status, at time: Date) -> UpdateAutomationReport {
        var report: UpdateAutomationReport
        switch status {
        case .empty: report = .init(phase: .idle)
        case .unavailable: report = .init(phase: .unverified)
        case .onDisk(let revision):
            report = .init(phase: .attention)
            report.installed = String(revision.prefix(12))
        case .verified(let revision, _, _):
            report = .init(phase: .waiting, wait: .notAuthorized)
            report.verified = String(revision.prefix(12))
        }
        report.running = String(running.revision.prefix(12))
        let workspace = directory.deletingLastPathComponent()
            .appendingPathComponent("Current.app", isDirectory: true)
        let placed = bundle.standardizedFileURL.path == workspace.standardizedFileURL.path
        report.blockers = (placed ? [] : [.workspace]) + UpdateAutomation.productionGaps
        let seconds = time.timeIntervalSince1970.rounded(.down)
        report.checkedAt = seconds.isFinite ? Date(timeIntervalSince1970: seconds) : nil
        return report
    }

    func inspect(identity: UpdateIdentity, now: () -> Date) -> Status {
        do {
            let start = now()
            let disk = try diskRevision()
            if disk != running.revision {
                let observed = try identity.inspect(bundle: bundle)
                guard observed.bundleID == identifier, observed.revision == disk else {
                    return .unavailable
                }
                return .onDisk(revision: disk)
            }
            let assessment = UpdateAssessment(
                channel: channel.name,
                publicKey: try Curve25519.Signing.PublicKey(rawRepresentation: channel.reviewKey),
                identity: identity
            )
            guard let stage = try UpdateStage.loadIfPresent(in: directory, assessment: assessment)
            else { return .empty }
            let release = stage.review.payload
            let expiry = Date(timeIntervalSince1970: Double(release.expiresAt))
            guard let seconds = Int64(exactly: start.timeIntervalSince1970.rounded(.down)),
                release.issuedAt <= seconds, seconds < release.expiresAt,
                release.installed.bundleID == identifier,
                release.installed.revision == running.revision,
                release.candidate.revision != running.revision,
                release.installedSequence == channel.sequence,
                release.candidateSequence > channel.sequence
            else { return .unavailable }
            try identity.verifyUpgrade(
                installed: bundle,
                candidate: stage.candidate,
                approval: .init(installed: release.installed, candidate: release.candidate),
                review: (release, channel.reviewKey)
            )
            try stage.validate()
            let checked = now()
            guard checked >= start, checked < expiry else { return .unavailable }
            return .verified(
                revision: release.candidate.revision,
                checkedAt: checked,
                expiresAt: expiry
            )
        } catch {
            return .unavailable
        }
    }

    private func diskRevision() throws -> String {
        let path = bundle.appendingPathComponent("Contents/Info.plist").path
        let fd = open(path, O_RDONLY | O_NOFOLLOW_ANY | O_NONBLOCK | O_CLOEXEC)
        guard fd >= 0 else { throw UpdateIdentity.Failure.invalidBundle }
        let file = FileHandle(fileDescriptor: fd)
        defer { try? file.close() }
        let limit = 1024 * 1024
        var attributes = stat()
        guard fstat(fd, &attributes) == 0, attributes.st_mode & S_IFMT == S_IFREG,
            attributes.st_nlink == 1, attributes.st_size > 0, attributes.st_size <= limit,
            let bytes = try file.read(upToCount: limit + 1), bytes.count == attributes.st_size,
            let info = try PropertyListSerialization.propertyList(
                from: bytes,
                options: [],
                format: nil
            ) as? [String: Any],
            info["CFBundleIdentifier"] as? String == identifier,
            let revision = info["RecallRevision"] as? String
        else { throw UpdateIdentity.Failure.invalidBundle }
        if revision == running.revision {
            guard AppBuildStamp(info: info) == running, try UpdateChannel(info: info) == channel
            else { throw UpdateIdentity.Failure.identityMismatch }
        }
        return revision
    }
}
